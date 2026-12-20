"""Capture the 31:35–31:45 Deadlock replay fight on horizon. See hosts/horizon/deadlock.md."""

import argparse
import ctypes
import fcntl
import json
import math
import os
from contextlib import ExitStack, contextmanager
from pathlib import Path
from statistics import fmean, median
import struct
import subprocess
import time


MODES = ("off", "256", "512", "1024", "data")
CLUSTERS = "deadlock.exe@4-7,8-11"
# MangoHud's logging hotkey at 31:30. Skip startup and leave a second after the fight.
START_NS, END_NS = 5_000_000_000, 15_000_000_000

# Panther Lake P-core raw events. TOPDOWN.SLOTS must lead the perf metrics group.
EVENTS = {
    "slots": 0x400, "fetch_latency": 0x8600, "memory_bound": 0x8700,
    "cycles": 0x3C, "instructions": 0xC0,
    "l2_code_miss": 0x2424, "l2_data_miss": 0x2124, "l3_miss_loads": 0x20D1,
    "code_occupancy": 0x220, "code_requests": 0x221,
    # EXE_ACTIVITY.BOUND_ON_LOADS / STORES and DTLB_LOAD_MISSES.WALK_ACTIVE, including cmask.
    "load_stall": 0x050021A6, "store_stall": 0x020040A6, "load_walk": 0x01001012,
}


@contextmanager
def counters(pid):
    fields = Path("/proc/cpuinfo").read_text().split("\n\n", 1)[0].splitlines()
    cpu = {k.strip(): v.strip() for k, _, v in (line.partition(":") for line in fields)}
    if (os.uname().machine != "x86_64" or cpu.get("vendor_id") != "GenuineIntel"
            or cpu.get("cpu family") != "6" or cpu.get("model") != "204"):
        raise ValueError("these counter encodings are for horizon's Panther Lake P-cores")
    pmu = int(Path("/sys/bus/event_source/devices/cpu_core/type").read_text())
    libc = ctypes.CDLL(None, use_errno=True)

    def open_event(name, event, read_format, flags, group):
        # perf_event_attr v0, user space only.
        attr = struct.pack("II5Q16x", pmu, 64, event, 0, 0, read_format, flags | (1 << 5) | (1 << 6))
        fd = libc.syscall(298, attr, pid, -1, group, 8)  # x86_64 perf_event_open, CLOEXEC
        if fd < 0:
            err = ctypes.get_errno()
            raise OSError(err, f"perf_event_open({name}): {os.strerror(err)}")
        stack.callback(os.close, fd)
        return fd

    with ExitStack() as stack:
        # One group with enabled/running times; the leader starts disabled.
        leader = -1
        for name, event in EVENTS.items():
            fd = open_event(name, event, 1 | 2 | 8, leader == -1, leader)
            if leader == -1:
                leader = fd
        # The NMI watchdog keeps one general counter, so the group shares the
        # rest with any warmer's sampling events. Pinned REF_CYCLES, alone on
        # fixed counter 2, runs whenever the main thread is on a P-core.
        residency = open_event("ref_cycles", 0x0300, 1 | 2, 1 | 4, -1)
        yield leader, residency


def read_counters(fds):
    leader, residency = fds
    fmt = struct.Struct(f"{len(EVENTS) + 3}Q")
    data = os.read(leader, fmt.size)
    if len(data) != fmt.size:
        raise ValueError("PMU group did not run; close other profilers")
    n, enabled, running, *values = fmt.unpack(data)
    _, oncpu, pcore = struct.unpack("3Q", os.read(residency, 24))
    if not oncpu or pcore < 0.98 * oncpu:
        raise ValueError(f"main thread was on P-cores for only {pcore}/{oncpu} ns; repeat the capture")
    # Multiplexed counts are scaled in metrics(); below half the window they are too noisy.
    if n != len(EVENTS) or not enabled or running < 0.5 * enabled:
        raise ValueError(f"insufficient P-core counter coverage ({running}/{enabled} ns); close other profilers")
    counts = dict(zip(EVENTS, values))
    if not all(counts[k] for k in ("slots", "cycles", "instructions", "code_requests")):
        raise ValueError("empty main-thread counters")
    return dict(enabled_ns=enabled, running_ns=running, oncpu_ns=oncpu, pcore_ns=pcore, **counts)


def log_owner(log):
    # Proton has several helpers with the same environment. Match the open file, not just the name.
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if proc.stat().st_uid != os.getuid() or (proc / "comm").read_text().strip() != "MainThrd":
                continue
            if b"deadlock.exe" not in (proc / "cmdline").read_bytes().lower():
                continue
            for fd in (proc / "fd").iterdir():
                try:
                    if fd.samefile(log):
                        return proc
                except FileNotFoundError:  # another thread closed the fd
                    continue
        except (FileNotFoundError, ProcessLookupError):
            continue
    raise ValueError(f"no live Deadlock main thread writing {log}")


def check_steam():
    """A running Steam keeps the tool paths it started with, even after a rebuild."""
    labs = set()
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if (proc / "comm").read_text().strip() != "steam":
                continue
            env = (proc / "environ").read_bytes().split(b"\0")
        except OSError:
            continue
        for entry in env:
            if entry.startswith(b"STEAM_EXTRA_COMPAT_TOOLS_PATHS="):
                # Compare store paths: some Steam processes list them with a trailing slash.
                labs.update("/".join(path.split("/")[:4]) for path in entry.split(b"=", 1)[1].decode().split(":")
                            if "-proton-ge-deadlock-lab-" in path)
    if not labs:
        return
    try:
        closure = subprocess.run(["nix-store", "-qR", "/run/current-system"],
                                 capture_output=True, text=True, check=True).stdout.split()
    except (OSError, subprocess.CalledProcessError):
        return
    if not labs <= set(closure):
        raise ValueError("Steam still has the Lab tool from before the last nixos-rebuild switch; "
                         "quit Steam completely and start it again")


def check_mode(proc, mode):
    with (proc / "maps").open() as maps:
        lab = next((line.split()[-1] for line in maps if "-proton-ge-deadlock-lab-" in line
                    and line.rstrip().endswith("/x86_64-unix/ntdll.so")), None)
    if not lab:
        raise ValueError("select GE-Proton-Deadlock-Lab and restart Deadlock")
    warm = {s for s in (proc / "environ").read_bytes().split(b"\0")
            if s.startswith((b"WINE_CODE_WARM=", b"WINE_CODE_WARM_BLOCK=", b"WINE_DATA_WARM="))}
    workers, samplers = [], []
    for comm in (proc / "task").glob("*/comm"):
        try:
            name = comm.read_text().strip()
            if name in ("wine-codewarm", "wine-datawarm"):
                workers.append((name, sorted(os.sched_getaffinity(int(comm.parent.name)))))
            elif name.startswith(("wine-cw-", "wine-dw-")):
                samplers.append(name)
        except (FileNotFoundError, ProcessLookupError):
            continue
    if mode == "off":
        if warm or workers or samplers:
            raise ValueError("not a true off launch: remove every WINE_CODE_WARM and WINE_DATA_WARM variable")
        return lab
    if mode == "data":
        if not workers and b"WINE_DATA_WARM" not in Path(lab).read_bytes():
            raise ValueError("this Lab build has no data warmer; after nixos-rebuild switch, "
                             "quit Steam completely and start it again")
        # wine-dw-idle means no sampled line sits on a 2 MiB page yet.
        env, worker, sampler = {f"WINE_DATA_WARM={CLUSTERS}".encode()}, "wine-datawarm", "wine-dw-64"
    else:
        env = {f"WINE_CODE_WARM={CLUSTERS}".encode(), f"WINE_CODE_WARM_BLOCK={mode}".encode()}
        worker, sampler = "wine-codewarm", f"wine-cw-{mode}"
    if warm != env or sorted(workers) != [(worker, [4, 5, 6, 7]), (worker, [8, 9, 10, 11])] or samplers != [sampler]:
        raise ValueError(f"expected two E-clusters and an active {sampler} sampler; got {workers}, {samplers}")
    return lab


def frame_rows(log):
    # MangoHud 0.8.4 flushes a numeric CSV row per present. Ignore system info and partial writes.
    deadline = time.monotonic() + 18
    with log.open("rb") as stream:
        header = None
        while time.monotonic() < deadline:
            line = stream.readline()
            if not line.endswith(b"\n"):
                stream.seek(-len(line), os.SEEK_CUR)
                time.sleep(0.004)
                continue
            fields = line.strip().split(b",")
            if header is None:
                if fields[0] == b"fps":
                    header = fields.index(b"elapsed"), fields.index(b"frametime")
                continue
            yield int(fields[header[0]]), float(fields[header[1]])
    raise ValueError("short MangoHud log; tap Left Shift+F2 once and let it finish")


def frame_stats(times):
    ordered = sorted(times)
    n = len(ordered)
    if n < 100 or ordered[0] <= 0 or not math.isfinite(sum(ordered)):
        raise ValueError("need at least 100 finite positive frame intervals")
    return dict(frames=n, fps=1000 / fmean(ordered), low=1000 / fmean(ordered[-math.ceil(n / 100):]),
                p50=median(ordered), p99=ordered[math.ceil(n * 0.99) - 1])


def measure(log, fds):
    rows = frame_rows(log)
    start = next(t for t, _ in rows if t >= START_NS)
    times = []
    begin = time.monotonic_ns()
    fcntl.ioctl(fds[0], 0x2400, 1)  # PERF_EVENT_IOC_ENABLE, whole group
    fcntl.ioctl(fds[1], 0x2400, 0)
    for end, ms in rows:
        times.append(ms)
        if end >= END_NS:
            break
    fcntl.ioctl(fds[0], 0x2401, 1)  # PERF_EVENT_IOC_DISABLE
    fcntl.ioctl(fds[1], 0x2401, 0)
    wall = time.monotonic_ns() - begin
    span = end - start
    if start > START_NS + 200_000_000 or abs(wall - span) > 50_000_000:
        raise ValueError("PMU and frame windows did not align; repeat the capture")
    if abs(sum(times) * 1e6 - span) > 0.02 * span:
        raise ValueError("not a continuous per-frame log; use log_interval=0")
    return dict(start_ns=start, end_ns=end, wall_ns=wall, counters=read_counters(fds), **frame_stats(times))


def capture(folder, mode):
    seen = set(folder.glob("*.csv"))
    warm = {"off": "", "data": f"WINE_DATA_WARM={CLUSTERS} "}.get(
        mode, f"WINE_CODE_WARM={CLUSTERS} WINE_CODE_WARM_BLOCK={mode} ")
    print(f"\n{mode}: launch a fresh Lab process with these Steam options:")
    print(f"{warm}MANGOHUD_CONFIG=no_display=1,log_interval=0,log_duration=16,output_folder={folder} "
          "WINE_QPC_TSC_UNORDERED=1 PROTON_ENABLE_WAYLAND=1 gamemoderun nvidia-offload mangohud %command% -vulkan")
    print("Play from 31:00 at 1x. Tap Left Shift+F2 at 31:30; stay in game through 31:46.", flush=True)
    while True:
        new = [p for p in folder.glob("*.csv") if p not in seen and not p.name.endswith("_summary.csv")]
        if new:
            break
        time.sleep(0.1)
    log, = new
    proc = log_owner(log)
    lab = check_mode(proc, mode)
    with counters(int(proc.name)) as fds:
        result = measure(log, fds)
    if check_mode(proc, mode) != lab:
        raise ValueError("Lab changed during capture")
    result.update(mode=mode, lab=lab, csv=log.name)
    with log.with_suffix(".replay.json").open("x") as out:
        json.dump(result, out, indent=2)
    print(f"{log.name}: {result['fps']:.1f} FPS, 1% low {result['low']:.1f}, p99 {result['p99']:.2f} ms")


def metrics(run):
    c = run["counters"]
    inst, cycles, slots = c["instructions"], c["cycles"], c["slots"]
    return (run["fps"], run["low"], run["p50"], run["p99"], inst / cycles,
            inst * c["enabled_ns"] / c["running_ns"] / run["frames"] / 1e6,
            c["l2_code_miss"] * 1000 / inst, c["code_occupancy"] / c["code_requests"],
            c["l2_data_miss"] * 1000 / inst, c["l3_miss_loads"] * 1000 / inst,
            c["fetch_latency"] * 100 / slots, c["memory_bound"] * 100 / slots,
            c["load_stall"] * 100 / cycles, c["store_stall"] * 100 / cycles, c["load_walk"] * 100 / cycles)


def compare(folder):
    runs = [json.loads(p.read_text()) for p in folder.glob("*.replay.json")]
    if not runs:
        raise ValueError("no completed captures in this directory")
    if len({r["lab"] for r in runs}) != 1:
        raise ValueError("different Lab builds; use a separate directory for each experiment")
    print("\nPer-run medians (FPS range across runs):")
    print("mode  n       FPS range    FPS   vs off    low    p50    p99    IPC Mins/f   L2i/k  cyc/rd  L2d/k   L3/k fetch%   mem%  load% store%  walk%")
    base = None
    for mode in MODES:
        rows = [metrics(r) for r in runs if r["mode"] == mode]
        if not rows:
            print(f"{mode:>4}  missing")
            continue
        fps, *rest = map(median, zip(*rows))
        if mode == "off":
            base = fps
        change = f"{fps / base - 1:+7.1%}" if base else "    n/a"
        print(f"{mode:>4} {len(rows):2} {min(rows)[0]:6.1f}–{max(rows)[0]:5.1f} {fps:7.2f} {change}"
              + "".join(f" {value:6.2f}" for value in rest))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="one directory per replay, camera and build")
    parser.add_argument("modes", nargs="*", choices=MODES, help="capture in order; omit to compare saved runs")
    args = parser.parse_args()
    folder = args.directory.expanduser().resolve()
    if args.modes:
        if any(c.isspace() or c in ",:;%" for c in str(folder)):
            parser.error("choose a simple path without spaces or MangoHud delimiters")
        folder.mkdir(parents=True, exist_ok=True)
        check_steam()
        for mode in args.modes:
            capture(folder, mode)
    compare(folder)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as exc:
        raise SystemExit(f"replay: {exc}") from exc
    except KeyboardInterrupt:
        raise SystemExit(130)
