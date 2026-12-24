"""Switch the MSI MS-2631 display MUX between hybrid and dGPU-only, then reboot.

Firmware protocol, checked against BIOS E2631IMS.114 (hosts/horizon/NOTES.md):
  1. MsiDCVarData data byte 5, bits 0-1: requested mode. Bits 2-3: mode applied
     at boot. Bit 4: MUX switch supported. Bit 6: discrete not offered.
  2. Setting bit 0 of EC 0xD1 raises ACPI query _Q90 -> SMI 0x11. The handler
     commits the request to CMOS and acknowledges with bit 1 of EC 0xD1.
  3. At boot the firmware applies the mode only if the variable and CMOS agree;
     otherwise it keeps the current one.
"""
import argparse
import fcntl
import glob
import json
import os
import struct
import subprocess
import sys
import time

VAR = "/sys/firmware/efi/efivars/MsiDCVarData-dd96baaf-145e-4f56-b1cf-193256298e99"
WMI = "/sys/kernel/debug/msi-wmi-platform-ABBC0F6E-8EA1-11D1-00A0-C90629100000*"
BOARD = "MS-2631"
MODES = {"hybrid": 0, "dgpu": 1}
NAMES = {0: "hybrid", 1: "dgpu", 2: "igpu"}
# Newest generation wins; survives rebuilds, unlike a full entry name.
DGPU_ENTRY = "nixos-generation-*-specialisation-dgpu-*"

ATTRS = struct.pack("<I", 7)  # NV | BS | RT
MODE_BYTE = 4 + 5  # efivarfs prepends 4 attribute bytes
SUPPORTED, NO_DISCRETE = 0x10, 0x40
EC_SWITCH, REQUEST, ACK = 0xD1, 0x01, 0x02

FS_IOC_GETFLAGS, FS_IOC_SETFLAGS = 0x80086601, 0x40086602
FS_IMMUTABLE_FL = 0x10


def read_var():
    with open(VAR, "rb") as f:
        raw = f.read()
    if len(raw) != 24 or raw[:4] != ATTRS or not raw[MODE_BYTE] & SUPPORTED:
        sys.exit(f"unexpected MsiDCVarData layout, not touching it: {raw.hex()}")
    return raw


def write_mode(mode):
    raw = bytearray(read_var())
    raw[MODE_BYTE] = raw[MODE_BYTE] & ~0x03 | mode
    fd = os.open(VAR, os.O_RDONLY)
    try:
        flags = struct.unpack("i", fcntl.ioctl(fd, FS_IOC_GETFLAGS, bytes(4)))[0]
        fcntl.ioctl(fd, FS_IOC_SETFLAGS, struct.pack("i", flags & ~FS_IMMUTABLE_FL))
        try:
            out = os.open(VAR, os.O_WRONLY)
            try:
                os.write(out, raw)
            finally:
                os.close(out)
        finally:
            fcntl.ioctl(fd, FS_IOC_SETFLAGS, struct.pack("i", flags))
    finally:
        os.close(fd)
    if read_var() != raw:
        raise RuntimeError("firmware did not keep the request in MsiDCVarData")


def wmi(method, *args):
    """Call an MSI WMI method; the kernel driver raises EIO if it reports failure."""
    with open(f"{glob.glob(WMI)[0]}/{method}", "r+b", buffering=0) as f:
        f.write(bytes(args).ljust(32, b"\0"))
        f.seek(0)
        return f.read(32)


def ec_switch():
    return wmi("get_ap")[2]  # status byte, EC 0xD0, EC 0xD1, ...


def commit():
    wmi("set_data", EC_SWITCH, ec_switch() & ~(REQUEST | ACK) | REQUEST)
    deadline = time.monotonic() + 5
    while not ec_switch() & ACK:
        if time.monotonic() > deadline:
            raise RuntimeError("firmware did not acknowledge the switch")
        time.sleep(0.1)


def booted_config():
    try:
        with open("/etc/specialisation") as f:
            return f.read().strip()
    except FileNotFoundError:
        return "hybrid"


def status():
    byte = read_var()[MODE_BYTE]
    current, requested = byte >> 2 & 3, byte & 3
    print(f"MUX:       {NAMES.get(current, current)}")
    print(f"next boot: {NAMES.get(requested, requested)}")
    print(f"config:    {booted_config()}")
    if NAMES.get(current) != booted_config():
        print("MUX and running NixOS config do not match; "
              "run `gpu-mode hybrid` or `gpu-mode dgpu`")


def switch(name, reboot):
    with open("/sys/class/dmi/id/board_name") as f:
        if f.read().strip() != BOARD:
            sys.exit(f"only verified on board {BOARD}")
    if os.geteuid() != 0:
        os.execvp("sudo", ["sudo", *sys.argv])

    before = read_var()[MODE_BYTE]
    if name == "dgpu":
        if before & NO_DISCRETE:
            sys.exit("firmware does not offer discrete mode")
        entries = json.loads(subprocess.check_output(["bootctl", "list", "--json=short"]))
        if not any("-specialisation-dgpu-" in (e.get("id") or "") for e in entries):
            sys.exit("no dgpu boot entry installed; rebuild first")
    if not glob.glob(WMI):
        sys.exit("msi-wmi-platform debugfs interface not found")

    try:
        write_mode(MODES[name])
        commit()
    except Exception:
        write_mode(before & 3)
        raise
    # Persistent, so later reboots keep matching the MUX. "" unsets it, back to
    # loader.conf's nixos-*, which sorts the normal entries first.
    subprocess.check_call(["bootctl", "set-default", DGPU_ENTRY if name == "dgpu" else ""])
    print(f"{name} mode set for the next boot")
    if reboot:
        subprocess.check_call(["systemctl", "reboot"])


parser = argparse.ArgumentParser(prog="gpu-mode", description="MSI display MUX switch")
parser.add_argument("mode", choices=[*MODES, "status"], nargs="?", default="status")
parser.add_argument("--no-reboot", action="store_true", help="apply on the next manual reboot")
opts = parser.parse_args()
if opts.mode == "status":
    status()
else:
    switch(opts.mode, not opts.no_reboot)
