# horizon: MSI Stealth 16 AI+ B3WH (MS-2631)

Core Ultra 9 386H (Panther Lake), RTX 5070 Ti Laptop (GB205M), Samsung
ATNA60DL07-0 OLED 2560x1600@240, BIOS E2631IMS.111, EC 2631EMS1.110.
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
- **powertop/`current_now` are wrong.** The EC reports battery current as a
  16-bit value that wraps: `current_now` ~ -64.28 A means 65536 - 64280 =
  ~1.26 A. powertop's per-device watts (e.g. "Wi-Fi 80 W") are garbage on this
  machine. upower's energy-rate is correct.
- **turbostat** cannot read package C-state counters on Panther Lake
  (`Pkg%pc10` unsupported); RAPL needs root.

### Usage log and A/B test (2026-12-04)

Scripts: `~/power-watch/` (`logger.py` + `analyze.py` for a usage log,
`abtest.py` for alternating A/B steps while a video plays; run with sudo). The
`psys` RAPL domain reads only ~3 W here and does not cover the whole platform;
use battery watts minus `package-0` for everything outside the SoC.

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
