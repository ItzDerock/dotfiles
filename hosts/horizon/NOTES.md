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
  overriding nwg-displays. Note: with `vrr = 1` Hyprland never engaged VRR
  (`VRR_ENABLED=0` though the connector reports `vrr_capable=1`); unexplained,
  check in a fullscreen game with Hyprland debug logs on.
- **powertop/`current_now` are wrong.** The EC reports battery current as a
  16-bit value that wraps: `current_now` ~ -64.28 A means 65536 - 64280 =
  ~1.26 A. powertop's per-device watts (e.g. "Wi-Fi 80 W") are garbage on this
  machine. upower's energy-rate is correct.
- **turbostat** cannot read package C-state counters on Panther Lake
  (`Pkg%pc10` unsupported); RAPL needs root.

### Open leads

1. **caelestia (quickshell) burns ~20% CPU continuously** (main thread +
   `QSGRenderThread`), even with nothing visibly animating. Pausing it
   (SIGSTOP) dropped Hyprland from ~26% to ~19% CPU. Find the animating
   component; every redraw interrupts PSR and renders at 240 Hz.
2. Several PCIe devices have runtime PM pinned `on` (Wi-Fi, BT, Ethernet,
   VMD, ISA bridge, ...); ASPM policy is `default`. Expected gain < 1 W.
3. If active-use draw stays high: switch the panel to a lower mode on battery
   and back to 240 Hz on AC automatically.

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
