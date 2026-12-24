# horizon: MSI Stealth 16 AI+ B3WH (MS-2631)

Core Ultra 9 386H (Panther Lake), RTX 5070 Ti Laptop (GB205M), Samsung
ATNA60DL07-0 OLED 2560x1600@240, BIOS E2631IMS.114, EC 2631EMS1.110.
Moved over from galaxy's NVMe (disk UUIDs and state versions unchanged).

## Hardware status

| Area | State |
|---|---|
| Storage | NVMe sits behind Intel VMD, which is locked on in the BIOS; `vmd` must be in the initrd |
| Wi-Fi | Intel BE213 (`iwlwifi`, `iwlmld` op mode), needs kernel 7.1+ |
| Ethernet | RTL8125 on `r8169` |
| GPUs | `xe` iGPU; NVIDIA 620.x open modules, PRIME offload, dGPU runtime-suspends (D3cold) |
| Speakers | Work with Realtek's RT1320 ACPI init-table patch (`pkgs/msi-stealth-audio.nix`); measured EQ applied, see Audio |
| msi-ec | Works with `patches/msi-ec-stealth-16-ai.patch` (.106 + .110 allowlisted) |
| Secure Boot | Lanzaboote, own keys + Microsoft + firmware builtin keys enrolled, enabled |
| TPM unlock | `tpm2-device=auto` configured; enroll per partition with `systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7` |
| Display colour | Hyprland loads `assets/display/horizon-truecolor-native.icm` |

## BIOS and USB-C display troubleshooting (2026-12-14)

### Where to look in MSI advanced mode

Paths and defaults below come from the [E2631IMS.114 setup forms](https://download.msi.com/bos_exe/nb/E2631IMS.114.zip)
(UEFIExtract, `Setup` PE32, English HII strings and IFR form references).
These are **firmware defaults, not readings of saved settings**. Some entries
are conditional. Photograph the current values before changing anything.

- **Advanced → Platform Settings → TCSS Platform Setting** (form `0x282D`,
  between VTIO and Skin thermal control config). Start here.
  - **USBC connector manager selection** is the UCSI setting. Options:
    **Disabled** (default) or **Auto** (platform policy, not forced on).
  - **BIOS-TCSS handshake** defaults to Enabled. **Type C retimer TX Compliance
    Mode** defaults to Disabled; leave it off, it's a test mode.
  - **PD Information** is a read-only section at the bottom, below the
    Thunderbolt submenu. Record **PD version for TCP0** through **TCP3**.
    The template says `N/A` until firmware populates it.
  - **Thunderbolt(TM) Configuration → USB4 Debug Level** offers Disabled,
    Error, Warning, Information and Verbose. Not known to log PD packets.
    **USB4 Capsule Debug Level** on the parent page is for firmware updates.
- **Advanced → System Agent (SA) Configuration → TCSS setup menu** (form
  `0x27B4`, after Graphics Configuration). Check IOM, PHY and TBT firmware
  versions, TBT IMR status, TCSS Port0–3, TCSS D3 Cold and **Tc Notify iGFX**
  (default Disabled). No evidence yet that changing it fixes hotplug.
- **Advanced → PCH-IO Configuration → USB Configuration → xDCI Support**
  is USB device/OTG mode, not a PD sniffer.

### What works and what fails

- ASUS XG349C, direct USB-C to USB-C: **3440×1440 at 119.88 Hz** verified
  on `DP-1`. Monitor OSD: System Setup → USB Setup → Type-C Bandwidth →
  **USB 2.0**, then replug. USB 3.1 limits the native mode to 60 Hz.
  If Hyprland still picks 60 Hz, the session-only command was
  `hyprctl eval 'hl.monitor({output="DP-1", mode="3440x1440@119.88"})'`.
  [144 Hz and 180 Hz (overclocked) require the full-size DisplayPort input](https://rog.asus.com/monitors/above-34-inches/rog-strix-xg349c-model/spec/).
- Generic USB-C to DP cable marked `8K60Hz`: no signal on either MSI port.
  Same cable and monitor work on the Samsung laptop and Galaxy S25 Ultra.
  Failed under Linux and Windows; still failed after flashing `.114`.
  Suspend/resume, EC reset, forced DRM detection, battery power, USB-C first
  and the monitor's DP 1.1 mode did not restore detection.
- Intel `xe`: `DP-1` maps to TC1, `DP-2` to TC2. No hotplug in the DRM debug
  capture; both AUX reads returned `ENXIO`. The driver can reject reads before
  sending them when it sees no connection. This does **not** identify which
  end failed or prove a bandwidth issue. A DP-only cable need not show in `lsusb`.
- Even on `.114`, `/sys/bus/acpi/devices/USBC000:00/status` was `0` and
  `/sys/class/typec` absent. `UcsiTabl` exposes `\_SB.UBTC` only when
  `USTC == 1 && TCCM != 0 && UCMS != 0`. No raw PD trace obtained.
  Compare these paths if testing Auto. UCSI may expose partner/Alt Mode state;
  `usbmon` cannot capture the CC-line negotiation. For a packet-level comparison,
  use a transparent PD analyzer on the MSI and a working host with the same cable.
- 2026-12-15: USB-C to USB-C on `DP-1` worked until s2idle at 00:09 and was gone
  after resume at 12:36. BIOS then had Tc Notify iGFX Enabled and connector
  manager Auto. Many replugs on both ports: the monitor reacted, but a 75 s
  `drm.debug=0x106` capture had zero hotplug/AUX lines. Register snapshot in
  that state (`intel_reg read`, from `intel-gpu-tools`, as root):
  `PICAINTERRUPT_ISR 0x16FE50 = 0` (no live DP-alt/TBT HPD),
  `TCSS_DDI_STATUS 0x161500/0x161504 = 0` (no ready, HPD or pin assignment),
  `PICAINTERRUPT_IER 0x16FE5C = 0x000f0fcf` and
  `XELPDP_PORT_HOTPLUG_CTL 0x16F270/0x16F470 = 0x44` (hotplug armed). So xe
  was listening; the Type-C subsystem never reported a partner.
  **Cause: the monitor, not the laptop.** A laptop reboot didn't help; with
  the same cable, the S25 Ultra reported a bad charger connection on the
  XG349C's USB-C port. Power-cycling the monitor fixed both. Working baseline
  (same reads): `0x16FE50 = 0x00010000` (DP-alt HPD on TC1),
  `0x161500 = 0x0600201d` (ready, HPD live, pin assignment C), hotplug
  controls unchanged. So `TCSS_DDI_STATUS = 0` with the monitor on means the
  partner side never got as far as DP Alt Mode; power-cycle the monitor first.

### Firmware changes relevant to this host

- Compared MSI's [.111](https://download.msi.com/bos_exe/nb/E2631IMS.111.zip),
  [.112](https://download.msi.com/bos_exe/nb/E2631IMS.112.zip) and `.114`.
  `.114` ZIP SHA-256: `628e6d577172be09f59a0c86e9da1c455cfeb497743d12494e89b2dd50743b15`.
- `.112` removed a fallback in DSDT `U4FN` that could clear native USB4
  capability in `_OSC`. Linux already reported USB4 OS control on `.111`.
  Graphics initialization changed, but the VBT changed only in version and
  checksum fields. EC, Intel IOM and Thunderbolt payloads and the `UcsiTabl`,
  `TcssSsdt` and `DTbtSsdt` ACPI tables were byte-identical across all three.
- `.114` fixed battery discharge reporting in `UPBS`, called by `_BST`:
  `Local1 &= 0xFFFF` after negation gives 897 mA instead of −64639 mA.
  The custom battery module was removed. Check `modinfo -n battery` for
  `kernel/drivers/acpi/` rather than `updates/`, then check `upower` on battery.
- Before another flash, keep the LUKS passphrase, BitLocker recovery key and
  a backup of `/var/lib/sbctl` available. Record Secure Boot, boot order and
  Native ASPM settings. MSI's bundled guide uses a FAT32 stick and
  **Advanced → UEFI BIOS Update** with AC power connected throughout.

## Display MUX switching (2026-12-24)

`gpu-mode dgpu` / `gpu-mode hybrid` / `gpu-mode status`
(`nixos/laptops/msi-gpu-mode.nix`, `pkgs/msi-gpu-mode.py`). Hybrid → discrete
worked on 2026-12-24 with a plain reboot; the way back is not tested yet. The
protocol below was read out of the `.114` image
(UEFIExtract, objdump, iasl) and agrees with
[msi-gpu-switcher](https://github.com/ElXreno/msi-gpu-switcher),
[msi-gpu-mode](https://github.com/ege-adam/msi-gpu-mode) and
[msi-gpu-mux-switch](https://github.com/steelbrain/msi-gpu-mux-switch).

- `MsiDCVarData` (20 bytes) data byte 5: bits 0-1 requested mode (0 hybrid,
  1 discrete, 2 iGPU only), bits 2-3 current mode (`MsiBoardDxe` refreshes
  them), bit 4 switch supported, bit 5 iGPU only supported, bit 6 discrete
  **not** supported. Hybrid reads `0x30`.
- Writing the variable alone does nothing. EC `0xD1` bit 0 → `_Q90` → SMI
  `0x11` (`MsiSGSmm`) copies the request to CMOS `0x4E` and sets `0xD1` bit 2
  for discrete, then bit 1 as the acknowledgement.
- At boot `MsiSG` applies the request only if CMOS and the variable agree, else
  it keeps the current mode. It then writes the setup options ("MSI VGA MODE",
  `Setup` 0x531; Primary Display and Internal Graphics, `SaSetup` 0x49/0x4A)
  and does a full reset (`0xCF9 = 0x0E`), so expect one extra restart.
- Discrete sets Internal Graphics to Disabled: no `00:02.0`, no `/dev/dri/igpu`,
  no Quick Sync, dGPU always on. Hence the `dgpu` specialisation.
- Seen in discrete mode: the panel is still `eDP-1`, backlight is `nvidia_0`,
  TPM unlock works. The dGPU exposes only `eDP-1` and `HDMI-A-1`; `DP-1`/`DP-2`
  (USB-C) belonged to the iGPU, so expect no USB-C monitors. The panel lists
  only 240 Hz, so power-saver's 120 Hz mode may not apply (not tested).
- Recovery: BIOS setup → "MSI VGA MODE" → MS-Hybrid MODE, then
  `sudo bootctl set-default ""` (or pick the normal entry in the boot menu).

## Power findings (2026-12-03)

Measured on battery, power-saver profile, brightness 200/400, dark desktop.

| Condition | Draw |
|---|---|
| Hands off, static screen | **9.3 W** (upower energy-rate) |
| Light use / terminal output | 15-19 W |

- **PSR works.** `i915_psr_status`: PSR1 enabled, `SRDENT` on a static screen.
  The panel has no Panel Replay. DMC firmware (`xe3lpd_dmc.bin` 2.36) reaches DC6.
  Interrupt rate at idle is low (~370 LOC/s total).
- **240 Hz is nearly free when static** because PSR stops the display engine.
  It only costs while content changes (scrolling, animations, video).
- **Never enable always-on VRR.** xe disables PSR whenever VRR is active
  (`intel_psr.c`: "Currently PSR doesn't work reliably with VRR enabled").
  `home-manager/overrides/horizon.nix` sets `vrr = 2` (fullscreen only),
  overriding nwg-displays. With `vrr = 2`, VRR does engage for fullscreen
  YouTube (`hyprctl monitors` shows `vrr: true`); with `vrr = 1` it never
  did (`VRR_ENABLED=0` though the connector reports `vrr_capable=1`).
- **Panel range is 48-240 Hz** (EDID range limits, fixed 426 kHz line rate), but
  only the 240 Hz mode is advertised.
- **Before BIOS `.114`**, `current_now` could report about −64.28 A for
  ~1.26 A discharge. Don't rely on powertop's per-device estimates from
  these measurements. See the `UPBS` fix above.
- **turbostat** cannot read package C-state counters on Panther Lake
  (`Pkg%pc10` unsupported); RAPL needs root.

### Usage log and A/B test (2026-12-04)

Scripts: `~/power-watch/` (`logger.py` + `analyze.py` for a usage log,
`abtest.py` for alternating A/B steps while a video plays; run with sudo). The
`psys` RAPL domain reads only ~3 W here and does not cover the whole platform;
use battery watts minus `package-0` for everything outside the SoC. (On AC
after the 2026-12-14 BIOS change, psys reads a plausible whole-platform
figure; see Power telemetry below.)

37 min of normal use:

| Activity | Brightness | Battery | Package | Uncore | GT0 RC6 |
|---|---|---|---|---|---|
| Static dark page (Claude) | 236 | 9.3-10 W | 1.5 W | 0 W | 99% |
| Mixed browsing | 156-236 | 13 W | 3.1 W | 0.2 W | 89% |
| KiCad fullscreen | 156 | 17 W | 6 W | 3 W | 66% |
| YouTube windowed | 400 | 26.5 W | 11.3 W | 7.1 W | 6% (GT0 at 2500 MHz) |

- Outside the SoC, ~8 W on a static dark page at 236, ~15 W with video at 400.
  On this OLED, white pages at 156 cost more than a dark page at 236.
- Video decode is on the iGPU (`RDD Process` on `vcs`); dGPU stays D3cold.
  The GPU load is Hyprland compositing (`rcs` ~35%), not decoding.
- YouTube Music (pear-desktop, Electron) renderer: 20-35% of a core while
  playing, ~130% for the first 8 min.
- caelestia/quickshell averaged ~3% CPU (the earlier ~20% did not reproduce).

A/B, windowed YouTube, brightness 320, 40 s steps (8 s settle), each change
compared with the baselines on either side. Baselines drifted 20.4 -> 24.4 W
battery, and package varied by ~0.7 W, so changes under ~1 W are noise.

| Change | Battery | Package | GT0 clock |
|---|---|---|---|
| GT0 `max_freq` 1200 MHz | -1.0 W | -1.2 W | 1300 -> 786 MHz |
| GT0 `min_freq` = RPn + `power_profile` power_saving | +0.4 W | +0.1 W | no change |
| Blur + shadows off (re-test, `hyprctl eval`, on AC, 3 pairs) | - | 0 / -0.28 / -0.26 W | GT0 RC6 0-5% -> 22-26% |
| Brightness 320 -> 200 | -1.55 W | (noise) | - |
| YouTube Music SIGSTOPped | -0.6 W | +0.5 W | - (not measurable) |
| Fullscreen (`hyprctl dispatch fullscreen 0`) | -1.9 W | -0.4 W | - |
| Fullscreen + `render:direct_scanout` 1 | (invalid: `hyprctl keyword` was rejected) | | |

Fullscreen saves mostly outside the SoC, consistent with the panel dropping to
the content rate under VRR (`vrr = 2`), but VRR state was not logged in the test.
Under the Lua config `hyprctl keyword` answers "unknown request"; set options
with `hyprctl eval 'hl.config({ ... })'`. The first run's blur and scanout steps
were no-ops because of this.

120 Hz vs 240 Hz (windowed YouTube, battery, power-saver, 3 pairs): battery
-1.7 / -2.4 / -2.0 W, package -1.7 / -1.6 / -0.7 W, GT0 RC6 1-17% -> 42-49%.
Hyprland requests a CVT mode (734.75 MHz, vtotal 1717); xe ignores its timings,
keeps the panel's fixed mode (1125.275 MHz) and stretches vtotal 1776 -> 3552
because 120 Hz is inside the 48-240 Hz VRR range. PSR still works at 120 Hz:
`PSR1 enabled`, `SRDENT` on a static screen.

Applied: GT0 capped at 1200 MHz in power-saver (`power-profile-apply`,
`nixos/laptops/msi-stealth-16-ai.nix`); panel at 120 Hz in power-saver
(`refresh_reconcile()` + `hyprland-refresh` user path unit,
`home-manager/overrides/horizon.nix`). Blur stays on: ~0.2 W is not worth the
readability loss.

### Platform vs panel (2026-12-04)

`~/power-watch/platform.py` (root: PCIe/NVMe/pmc_core dumps, battery W, PC10
and S0ix from `low_power_idle_*_residency_us`) and `audio.py` (no root).

| Static dark page, battery | Battery | PC10 | S0ix |
|---|---|---|---|
| Open WebUI tab open (holds a silent Web Audio stream) | 11.0 W | 0% | 0% |
| Silent `pw-cat` stream (quantum 256), no tab | 8.3 W | 16% | 4% |
| ... with `clock.force-quantum` 1024 / 2048 | 8.0 / 7.8 W | 15 / 24% | 4 / 6% |
| No audio stream | **6.5 W** | 75% | 58-64% |
| No audio stream, panel off (DPMS) | **2.7 W** | 72% | 53% |

- The panel on a dark static page is ~3.8 W. The old "~8 W outside the SoC"
  included an open audio stream: any running stream costs ~1.8 W (audio DSP,
  amps, PipeWire) and blocks PC10/S0ix; the Open WebUI tab cost ~2.7 W more.
  Firefox keeps a stream open as long as a page's AudioContext runs, silent or not.
- PCIe is fine: BIOS enables ASPM L1 + L1.2 on both NVMe drives, Ethernet and
  the Type-C ports (FADT forbids OS ASPM control, so Linux can't change it). Both
  NVMe drives have APST on and sit in PS4. Wi-Fi power save is on.
- Native ASPM (BIOS option, enabled 2026-12-13) gives Linux ASPM control, and
  the firmware then leaves the Ethernet link (`00:1c.0` -> `56:00.0`) with ASPM
  off. r8169 also disables L1 itself (the RTL8125B lacks the `0xc0b2` "ASPM
  safe" flag). Applied: `pcie_aspm.policy=powersupersave` plus a udev rule that
  re-enables L1/L1.1/L1.2 on the Ethernet link after probe, i.e. the old BIOS
  state. The writes must happen in D0: on the runtime-suspended device the
  PCI-PM substates stay off and the endpoint's saved LnkCtl overwrites them on
  resume. The dGPU root port (`00:06.2`) has no ASPM. Battery effect not yet
  measured.
- pmc_core `s0ix_blocker` ranks XHCI first, but letting the MSI MysticLight USB
  controller (`3-6`, `power/control=on`) autosuspend made things worse (9.2 W,
  PC10 24%): leave it.
- The speaker EQ filter chain costs nothing measurable: silent stream 8.3 W with
  it and 8.3-8.4 W bypassed (`audio.py eq`, 2 pairs). The ~1.8 W is the audio
  hardware path itself (SOF DSP, SoundWire, amps keeping the package out of
  PC10); PipeWire already suspends the sink 5 s after the last stream closes.

### Music over Bluetooth (2026-12-10)

ytm-rs (0.4.1, rodio/cpal through pipewire-alsa) to FreeBuds Pro 5, AAC,
brightness 380, power-saver, `~/power-watch/music.py`:

| Step | Battery | Package | PC10 |
|---|---|---|---|
| AAC (baseline) | 14.0-14.3 W | 3.1-3.4 W | 2.9% |
| SBC | 14.8 W | 3.5 W | 2.4% |

- The playback chain is cheap: ytm-rs ~2.4% CPU, pipewire and bluetoothd ~0%.
  SBC saves nothing over AAC. Package is ~3.3 W of ~14 W; the rest is outside
  the SoC (mostly the panel at 380).
- `clock.force-quantum` 8192 makes the Bluetooth sink cut in and out: keep the
  default (max 2048).
- ytm-rs keeps its output stream open while paused (rodio opens the device
  once), so pausing saves nothing; quitting it does.

Where the power goes (same setup, brightness 220, music playing, 24 s
windows, two pairs each):

| Screen | Battery | Package | PSR entered |
|---|---|---|---|
| DPMS off | 5.2-5.3 W | 1.3 W | - |
| Empty workspace (static) | 9.8-11.4 W | 1.3-2.0 W | 95-100% |
| Terminal with an animating TUI (omp spinner), 3.6% mean linear level | 13.7-14.4 W | 3.0-3.5 W | 3-6% |

- A constantly redrawing window costs ~3-4.5 W over a static screen even when the
  screen is nearly black: ~2 W package, the rest the panel and eDP link
  leaving self-refresh (PSR1 only; no PSR2 selective update or Panel Replay).
- DPMS under the Lua config:
  `hyprctl eval 'hl.dispatch(hl.dsp.dpms({ action = "off" }))'`;
  `hyprctl dispatch dpms off` fails with a Lua syntax error.

## Power telemetry: RAPL and Intel PMT (2026-12-14)

BIOS options **PowerMeter** and **Telemetry** were enabled before this check.
No standard hwmon power gauge exists: no ACPI power meter (`ACPI000D`), `ADP1`
has no readings, `msi_wmi_platform` reports only fans, and `BAT1` reports
voltage and current only (current is 0 on AC).

| Source | Path | Access |
|---|---|---|
| RAPL (MSR) | `/sys/class/powercap/intel-rapl:0` package, `:0:0` core, `:0:1` uncore (= iGPU), `:0:2` dram; `intel-rapl:1` psys | `energy_uj` mode 0400, root only |
| RAPL (MMIO) | `intel-rapl-mmio:0` package, `:0:0` dram | root only |
| Intel PMT | `/sys/class/intel_pmt/telem1`-`telem10`, file `telem` | 0440 root:root, binary |

Idle on AC (battery full, not charging), 2 s average, read with pkexec:

| Rail | RAPL | PMT `telem2` |
|---|---|---|
| Platform (psys) | 14.64 W | 14.64 W `PSYS_ENERGY` |
| Package | 7.01 W | 7.01 W `PACKAGE_ENERGY` |
| Cores | 2.39 W | 2.48 W `VCCIA_ENERGY` |
| iGPU | 2.50 W (uncore) | 2.73 W `VCCGT_ENERGY` |
| DRAM | 0.86 W | - |
| NPU | - | 0.00 W `VPU_ENERGY` (idle) |

- The same `intel_vsec`, `intel_pmc_ssram_telemetry` and RAPL domains
  (psys included) appear in every journaled boot back to 2026-12-04, so the
  toggles added no devices. The kernel does not log the telem region count,
  and it is unknown whether psys returned real data before.
- psys at ~2x package is plausible as whole-platform power. The 2026-12-04
  battery run saw only ~3 W, so check on battery that psys tracks
  `upower` energy-rate before using it in place of battery watts. To see
  whether PowerMeter feeds it, disable both options, reboot and compare.
- PMT mostly duplicates RAPL. Extras: NPU energy, IA VR voltage (only valid
  on the internal VR), and PL1/PL2/psys-PL limit residency and transition
  counters (PL2 had limited 191 times, PL1 and psys PL never).
- Decoding: definitions from [intel/Intel-PMT](https://github.com/intel/Intel-PMT)
  `xml/PTL/`. `telem2` GUID `0x3086000` (3352 bytes) = `PTL/0` Punit
  aggregator; `telem1` `0x3086100` = `PTL/1`, no power fields. Sample groups
  are consecutive 64-bit words. Energy counters are little-endian u64,
  raw / 16384 = joules: `PSYS_ENERGY` byte 1616, `PACKAGE_ENERGY` 1624,
  `VCCIA_ENERGY` 1632, `VCCGT_ENERGY` 1640, `VPU_ENERGY` 1648 (low 32 bits
  only). Residencies are 38.4 MHz ticks. `PL2_LIMITED_COUNTER` is u32 at byte
  1940, `PL1_LIMITED_COUNTER` at 1944.
- `telem3`-`telem10` (PMC at `00:14.2`; GUIDs `0x47179370`, `0x33405810`,
  `0x25734732`, `0x33302935`, `0x4772882`, `0x12437394`, `0x17491217`,
  `0x32321517`) are not in Intel-PMT, so they can't be decoded; several words
  change over time.
- Live view: `sudo turbostat --show PkgWatt,CorWatt,GFXWatt,SysWatt -i 1`
  (`SysWatt` = psys). Opening `energy_uj` to users via udev brings back the
  PLATYPUS side channel; keep it root-only.

## dGPU on USB-C power (2026-12-06)

On a 100 W USB-C PD charger the dGPU sat in P8 at 180 MHz (~12 W) while
gaming; on battery it ran normally. The cause is the EC's ACPI D-Notifier, not
the power limit, `nvidia-powerd` or `msi-ec shift_mode`.

- The EC raises queries `0xD1`-`0xD5`; DSDT `_QD1`..`_QD5` do
  `Notify (\_SB.PC00.RP11.PXSX, 0xD1..0xD5)`. EC field `PDWM` (EC `0x30` bit 2)
  is set only on USB-C PD power (`0x30`: `0x07` USB-C, `0x02` battery).
- On USB-C the EC sends **D3** as soon as the GPU draws ~27 W (traced with
  `drivers/acpi/ec.c` dynamic debug).
- Holding each level on USB-C (Deadlock running):

| Level | GPU limit | Result |
|---|---|---|
| D1 | 58.75 W (boost bursts to 125 W) | P4, 1.4-2.1 GHz, 26-42 W, charger keeps up |
| D2 | 40 W | P4, 0.9-1.5 GHz, 20-29 W |
| D3 | 30 W | P8, 180 MHz |
| D4 | 20 W | P8 |
| D5 | 10 W | P8 |

- On battery the limit is 55-65 W (Dynamic Boost); on USB-C at D3 it is 30 W.
  `nvidia-smi -pl` is unsupported on this GPU; `-lgc` cannot override P8.
- `NVRM: ... failed to get platform power mode from SBIOS` is harmless: the
  BIOS lacks that optional GPS `_DSM` subfunction; each one marks an EC
  status-change event.
- D1 is not sustainable on the 100 W PD charger: once the GPU passes ~44 W the
  EC drops the USB-C input every ~5 s (EC `0x30` `0x07`->`0x02`, `ADP1` 1->0,
  battery Discharging for ~2 s) and the driver falls to its battery budget
  (60 W limit, ~29 W draw). Stopping charging (`charge_control_end_threshold`)
  changes nothing, and total draw is only ~55-60 W, so it is EC policy or the
  negotiated contract (no UCSI here to read it). There is no hybrid
  adapter+battery mode. D2 holds 40 W for 30 s with the input up and charging.
- Applied: `pkgs/msi-dgpu-dnotifier` registers EC query handlers for
  `0xD1`-`0xD5` (they run before the firmware's `_Qxx`). On USB-C PD it
  replaces worse levels with `usbc_level`, which `power-profile-apply` sets
  from the power profile: performance and balanced D2, power-saver 0 (firmware). D1 by
  hand (`echo 1 > /sys/module/msi_dgpu_dnotifier/parameters/usbc_level`).
  Battery and barrel power always get the EC's own level. Only firmware
  methods are called, so no DSDT override.

## CPU power limit while gaming (2026-12-10)

Deadlock under 100 fps on the 240 W barrel charger, performance profile: the
game's main thread ran 86% of wall time (1% runqueue wait), dGPU at ~48% SM,
P4, ~60 W of a 110-119 W Dynamic Boost limit (max 125 W). Package sat at
24.9 W against MMIO PL1 25 W (PL2 45 W), P-cores at ~4.1 GHz of 4.9-5.0.

- The firmware's DTT data vault (`INTC10D4:00/data_vault`, LZMA after `REPO`)
  sets PL1 by adaptive target, keyed on Oem1 (`odvp1`): 4 under shift_mode
  turbo (observed); target names suggest 1 = balance, 2 = eco, 7 = APEX. On AC,
  Oem1 4 is PL1 = PL2 = 80 W (APEX 90 W), dropping to PL1 35-50 W when
  `\_UP_.VSE2` reaches 74 C; balance 50 W; eco 20-25 W. On DC, PL1 50 / PL2 56 W.
- The AC targets depend on DTT virtual sensors (`\_UP_.VSE2`/`VSE4`); no
  thermald target matches. MMIO PL1 read 25 W on 2026-12-10 after 14 resumes
  in that boot (likely the firmware resetting it on resume; not traced).
- thermald (`--adaptive`) drives the same MMIO PL1. At engine init, ~6 s after
  its unit starts and with no readiness signal, it writes the PPCC maximum
  from `00:04.0/power_limits` (200 W) to PL1: right after the 2026-12-11 boot
  MMIO read PL1 200 W / PL2 45 W. Past TCPU 80 C (default `IETM.D0` PSVT) it
  throttles from the measured package power and writes 200 W on release; on
  exit it restores the PL1 it found at startup. It also sets the MSR PL1 to
  200 W.
- Applied: `power-profile-apply` sets MMIO PL1/PL2 75/75 W in performance on
  barrel power, with thermald stopped (`/run/thermald-paused` blocks restarts).
  Otherwise PL2 goes back to 45 W and thermald runs and owns PL1. USB-C PD is
  told apart by the `msi_dgpu_dnotifier` `usbc_pd` parameter (EC field PDWM).
- Stopping thermald can leave a per-CPU frequency cap behind. At 22:10 on
  2026-12-17, with thermald stopped since 17:21, CPU0's `scaling_max_freq`
  sat at its 400 MHz minimum while the other cores were uncapped (busy loop:
  CPU0 400 MHz, CPU1 3.84 GHz). thermald (`cthd_cdev_cpufreq`) and
  nvidia-powerd (`LinuxCpuActuator`) can both write `scaling_max_freq`;
  nvidia-powerd kept running and left CPU0 alone for 2.5 h after a manual
  reset, so likely thermald (not traced). Applied: after the stop,
  `power-profile-apply` sets every policy's `scaling_max_freq` to its
  `cpuinfo_max_freq`.
- The script reads the profile from ppd's `state.ini`: at boot it
  D-Bus-activated ppd and got a non-performance answer before the saved
  performance profile was restored (shift_mode came up comfort).

## Deadlock CPU bottleneck (2026-12-13)

Benchmark: `map dl_midtown` (local listen server), standing at mid, Vulkan,
DLSS, on barrel power. ~120-130 fps, CPU-bound: main thread ~6.5 ms/frame,
dGPU 60-70% busy. The local server (`server.dll`) is 11-14% of main-thread
samples and ~21% of its L3 misses, so online matches cost less.

- Clocks and limits are not it: P-cores at 4.53 GHz against the 3-4-core
  turbo bin of 4.6 GHz, package ~30 W of the 75 W PL1, no thermal throttling.
  Raising core/uncore frequency floors, thread pinning, DX11 (DXVK), direct
  scanout and engine convars gained nothing measurable, except
  `r_vulkan_accurate_renderarea false` (~+2%).
- Memory/front end: main-thread IPC ~0.72; 43% of slots memory-bound; 26% of
  cycles waiting on code from beyond L2 (10.7 L2 code misses/k-instr); ~118 ns
  per L3-miss request. Deadlock is ~98% of P-core L3 traffic, so background
  apps are not evicting it. No CAT/CQM (CPUID 0x10 has no L2/L3 allocation).
- Hardware prefetchers (MSR 0x1A4, undocumented for 06_CCH; P-cores read 0,
  E-cores 0x4): bit 0 off cut wasted prefetches ~47% but fps -4%; bit 1 has no
  measurable effect; both off -2.7%. Left at firmware defaults.
- Huge pages: THP is `always`, but on a long-running system only 37% of the
  game's 6.5 GB heap was huge (faults fall back to 4 KiB under
  `defrag=defer+madvise`; khugepaged is too slow). `process_madvise(MADV_COLLAPSE)`
  from outside took it to 89% in ~2 s with no visible hitch: page-walk cycles
  9.7% -> 3.9% (main), TLB-miss loads -69%, IPC +2.8% (main) / +4.6% (all hot
  threads), fps 121.7 -> 126.5, p99 16.8 -> 15.5 ms (10 x 2 s windows each).
- Applied: `nixos/game-thp.nix` (`rockcfg.gaming.thpCollapse`), a GameMode-gated
  root service that collapses populated, not-yet-huge chunks of Steam games'
  heap every 30 s on the E-cores.
- Idle states (2026-12-13, interleaved 2 s windows, 4 pairs each): P-cores
  enter C1E ~3000 times/s and C6S/C10 ~860 times/s while gaming. Disabling
  only C6S/C10: fps -1.1%, no change in L2 code misses (an earlier -14% was a
  scene change). Disabling C1E/C6S/C10 (POLL and C1 left): fps +6.8% (+3.0 to
  +9.3%), main-thread time per frame -3.3%, IPC and cache misses unchanged, so
  the gain is wake-up cost, not cache. Applied: `nixos/game-cpu-idle.nix`
  (`rockcfg.gaming.cpuIdleLimit`), GameMode-gated, cores 0-3. Idle power cost
  not measured.
- The collapse service's first run failed: `/proc/<pid>/pagemap` is 0400
  owned by the game's uid, so it needs `CAP_DAC_READ_SEARCH` as well.
- Compaction (2026-12-20): `game-thp-collapse` compacted memory once at its
  own start; moved to `nixos/game-compact.nix`
  (`rockcfg.gaming.compactOnStart`) so every GameMode game gets free 2 MiB
  blocks to fault into while loading. In collapser logs the first pass after
  compaction often succeeded (468/512 chunks on 2026-12-18) but passes a few
  minutes in mostly failed with ENOMEM (2/512 on 2026-12-19): one compaction
  doesn't hold for a whole session.

## Audio

- Speaker init: Realtek's DSP-bypass ACPI-table patch, from
  https://github.com/thesofproject/linux/issues/5925. The amp's own DSP
  (speaker protection, tuning) is **not** used, so keep software EQ boosts
  modest and high-pass the low end.
- The 1amp topology (`sof-sdca-1amp-id2.tplg`) means one SoundWire amp bus,
  not one amp; both RT1320s are driven.

### Speaker EQ (2026-12-04)

- Measured with a Samson G-Track Pro (omni, uncalibrated) ~55 cm in front at
  ear height: log sweeps at 50% volume, 5 positions (agree within 1.4 dB) plus
  left/right-only. Scripts: `~/speaker-cal/measure.py`, `design.py`.
- Raw response (re 1-4 kHz): nothing useful below ~250 Hz (-12 dB at 300,
  -28 dB at 200), a +4 dB resonance at ~600 Hz (the "tinny/honky" part), dips
  at 800 Hz and 2.6 kHz, rolling off above ~14 kHz.
- Both speakers together lose much more treble at the mic than either alone,
  identically at every position: likely a small left/right timing offset. The
  fit uses single-speaker curves above 3 kHz.
- EQ (`nixos/laptops/msi-stealth-16-ai.nix`): PipeWire `param_eq` as a
  WirePlumber smart filter on the Speaker sink. 4th-order high-pass at 170 Hz,
  +4 dB warmth at 330 Hz, fitted peaking filters 420 Hz-14 kHz; total boost
  capped at +4 dB and offset by a -4.54 dB preamp, so no frequency gets more
  drive than without EQ.
- Verified by re-measuring through the EQ: 600 Hz +3.9 -> +0.2 dB, 800 Hz
  -4.4 -> -1.1 dB, spread 420 Hz-8 kHz 2.6 -> 1.85 dB.

### Psychoacoustic bass (2026-12-04)

- Calf Bass Enhancer (LV2) was inaudible here: it makes mostly 2nd/3rd
  harmonics, which for bass notes land at 120-300 Hz, still below where these
  speakers play. Measured on the sink monitor: its 300-600 Hz output was ~55 dB
  below the input bass.
- Replaced by a built-in-only chain in the same filter (no plugin package):
  bass 40-150 Hz -> x1000 (three x10 `linear` stages; `Mult` caps at 10) ->
  clamp +-1 (square wave, odd harmonics) x bass envelope (|x| lowpassed at
  12 Hz) -> band 280 Hz-1 kHz -> amount -> mixed in ahead of the EQ.
  Harmonics track the bass level 1:1 (-24 dB in -> -24 dB out) and put ~40 dB
  more into 300-600 Hz than Calf.
- Amount 0.8 by ear; 1.0 starts to buzz. Scope 150 Hz, lowest harmonic 280 Hz.
- Measuring tip: a recorder targeting the Speaker sink's monitor gets redirected
  by the smart filter to the filter *input*; link to `<sink>:monitor_FL/FR` by
  hand (`node.autoconnect = false`) to capture what reaches the amps.
