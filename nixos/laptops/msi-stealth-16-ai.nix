{ config, pkgs, lib, ... }:
let
  kernelPackages = config.boot.kernelPackages;
  msiEc = kernelPackages.msi-ec.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../../patches/msi-ec-stealth-16-ai.patch ];
  });
  rt1320 = kernelPackages.callPackage ../../pkgs/msi-stealth-audio.nix { };

  # Render GT clock limits; the PCI address is fixed, card numbering is not.
  gtFreq = "/sys/bus/pci/devices/0000:00:02.0/tile0/gt0/freq0";
  msiEcDir = "/sys/devices/platform/msi-ec";

  # dGPU D-Notifier cap on USB-C power, per power profile. Measured on the 100 W
  # PD charger: D2 holds 40 W steadily; D1 (58.75 W) makes the EC cut the USB-C
  # input every ~5 s once the GPU passes ~44 W, so D1 is set by hand only.
  dgpuLevel = "/sys/module/msi_dgpu_dnotifier/parameters/usbc_level";
  usbcPd = "/sys/module/msi_dgpu_dnotifier/parameters/usbc_pd";

  # CPU package limits. The DTT adaptive table in firmware (GDDV) asks for
  # PL1 = PL2 = 80 W on AC in turbo (odvp1 = 4), gated on DTT virtual sensors
  # (\_UP_.VSE2/4); no thermald target matches. After resume the MMIO domain
  # reads PL1 25 W, which held the P-cores near 4.1 GHz while gaming. The MSR
  # domain (200 W) does not bind. The raised limit is barrel-only: on the 100 W
  # USB-C PD charger the EC already drops the input once the dGPU passes ~44 W.
  #
  # thermald drives the same MMIO PL1: at engine init (seconds after its unit
  # starts, with no readiness signal) it writes the PPCC maximum (200 W from
  # 00:04.0/power_limits) to PL1, throttles from the measured package power
  # past TCPU 80 C (IETM.D0 PSVT) and writes 200 W again on release; on exit it
  # restores the PL1 it found at startup. So in raised mode thermald is stopped
  # first (its exit restore would undo the write) and kept from starting; CPU
  # TjMax throttling and the EC fans remain. Everywhere else PL1 stays
  # thermald's and only PL2 goes back to the firmware's 45 W.
  # Stopping thermald can leave a per-CPU frequency cap behind (2026-12-17:
  # CPU0 held at its 400 MHz minimum, the other cores uncapped), so after the
  # stop every cpufreq policy's scaling_max_freq returns to cpuinfo_max_freq.
  rapl = "/sys/class/powercap/intel-rapl-mmio:0";
  thermaldPaused = "/run/thermald-paused";
  thermald = config.services.thermald.enable;
  dgpuDnotifier = kernelPackages.callPackage ../../pkgs/msi-dgpu-dnotifier { };

  # Everything that follows the power profile (system side):
  #   power-saver: iGPU GT capped at 1200 MHz, USB-C dGPU level firmware,
  #                EC shift_mode eco + super_battery on
  #   balanced:    iGPU uncapped, USB-C dGPU D2, shift_mode comfort
  #   performance: iGPU uncapped, USB-C dGPU D2, shift_mode turbo; on barrel
  #                power CPU PL1/PL2 75/75 W with thermald stopped
  #
  # The profile comes from power-profiles-daemon's state.ini, not D-Bus: at boot
  # this unit D-Bus-activated the daemon and got a non-performance profile back
  # before the saved one was restored (the restore does not rewrite state.ini).
  profileApply = pkgs.writeShellApplication {
    name = "power-profile-apply";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      profile=$(sed -n 's/^Profile=//p' /var/lib/power-profiles-daemon/state.ini)
      # No iGPU in dGPU-only MUX mode (msi-gpu-mode.nix).
      gt_rp0=$(cat ${gtFreq}/rp0_freq 2>/dev/null || true)
      case "$profile" in
        power-saver)
          gt_max=1200 usbc=0 shift_mode=eco super_battery=on ;;
        performance)
          gt_max=$gt_rp0 usbc=2 shift_mode=turbo super_battery=off ;;
        *)
          gt_max=$gt_rp0 usbc=2 shift_mode=comfort super_battery=off ;;
      esac
      if [ -n "$gt_rp0" ]; then
        echo "$gt_max" > ${gtFreq}/max_freq
      fi
      echo "$usbc" > ${dgpuLevel}
      echo "$shift_mode" > ${msiEcDir}/shift_mode
      echo "$super_battery" > ${msiEcDir}/super_battery
      if [ "$profile" = performance ] \
        && [ "$(cat /sys/class/power_supply/ADP1/online)" = 1 ] \
        && [ "$(cat ${usbcPd})" = 0 ]; then
        ${lib.optionalString thermald ''
          touch ${thermaldPaused}
          systemctl stop thermald.service
          for policy in /sys/devices/system/cpu/cpufreq/policy*; do
            cat "$policy/cpuinfo_max_freq" > "$policy/scaling_max_freq"
          done
        ''}
        echo 75000000 > ${rapl}/constraint_1_power_limit_uw
        echo 75000000 > ${rapl}/constraint_0_power_limit_uw
      else
        echo 45000000 > ${rapl}/constraint_1_power_limit_uw
        ${lib.optionalString (!thermald) ''
          echo 25000000 > ${rapl}/constraint_0_power_limit_uw
        ''}
        ${lib.optionalString thermald ''
          rm -f ${thermaldPaused}
          systemctl start thermald.service
        ''}
      fi
    '';
  };

  # Diagnostic (2026-12-20): after some resumes every core holds 400 MHz for
  # about a minute; not caught yet. For 2 min after each resume this logs every
  # 2 s what can hold the clocks down: PERF_LIMIT_REASONS (MSR 0x64F: PROCHOT,
  # THERMAL, PL1, PL2, ...), the package thermal status (0x1B1 bit 2 = external
  # PROCHOT, bit 10 = power limit), MMIO PL1/PL2 against measured package power,
  # the lowest scaling_max_freq (thermald and nvidia-powerd write it), and
  # max_perf_pct. Read with `journalctl -u resume-clock-probe -b`.
  clockProbe = pkgs.writeShellApplication {
    name = "resume-clock-probe";
    runtimeInputs = [ pkgs.msr-tools pkgs.systemd ];
    text = ''
      names=([0]=PROCHOT [1]=THERMAL [4]=RSR [5]=RATL [6]=VR_THERM [7]=VR_TDC [8]=OTHER [10]=PL1 [11]=PL2 [12]=MAX_TURBO [13]=TURBO_ATTEN)
      reasons() {
        local v=$(( $1 & 0xffff )) out="" i
        for i in "''${!names[@]}"; do
          (( v >> i & 1 )) && out+="''${names[i]},"
        done
        echo "''${out:-none}"
      }
      uw_to_w() { echo $(( $(cat "$1") / 1000000 )); }

      energy=/sys/class/powercap/intel-rapl:0/energy_uj
      range=$(cat /sys/class/powercap/intel-rapl:0/max_energy_range_uj)
      pkg_temp=$(grep -lx x86_pkg_temp /sys/class/thermal/thermal_zone*/type)
      pkg_temp=''${pkg_temp%/type}/temp
      echo "BD_PROCHOT enable (0x1FC bit 0): $(rdmsr -p 0 -f 0:0 0x1fc)"

      prev=$(cat "$energy")
      for t in $(seq 2 2 120); do
        sleep 2
        now=$(cat "$energy")
        watts=$(( ((now - prev + range) % range) / 2000000 ))
        prev=$now

        cur=0 cap=999999999
        for p in /sys/devices/system/cpu/cpufreq/policy*; do
          f=$(cat "$p/scaling_cur_freq") m=$(cat "$p/scaling_max_freq")
          (( f > cur )) && cur=$f
          (( m < cap )) && cap=$m
        done

        echo "t=''${t}s fastest=$((cur / 1000))MHz min_cap=$((cap / 1000))MHz" \
          "limits=$(reasons "$(rdmsr -p 0 -c 0x64f)")" \
          "pkg_therm=$(rdmsr -p 0 -c 0x1b1)" \
          "pkg=''${watts}W/PL1 $(uw_to_w ${rapl}/constraint_0_power_limit_uw)W/PL2 $(uw_to_w ${rapl}/constraint_1_power_limit_uw)W" \
          "temp=$(( $(cat "$pkg_temp") / 1000 ))C" \
          "max_perf_pct=$(cat /sys/devices/system/cpu/intel_pstate/max_perf_pct)" \
          "ac=$(cat /sys/class/power_supply/ADP1/online) usbc_pd=$(cat ${usbcPd})" \
          "thermald=$(systemctl is-active thermald.service || true)"
      done
    '';
  };
in
{
  imports = [ ./msi-gpu-mode.nix ];

  # BE213 needs >=7.1; the pinned CachyOS release currently supplies 7.3.6.
  # https://www.intel.com/content/www/us/en/support/articles/000005511/wireless.html
  boot.kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-latest-lto-x86_64-v3;
  assertions = [
    {
      assertion = lib.versionAtLeast kernelPackages.kernel.version "7.3";
      message = "MSI Stealth 16 AI+ requires Linux 7.3+ with the RT1320 audio workaround.";
    }
    {
      assertion = config.hardware.nvidia.open
        && lib.versionAtLeast config.hardware.nvidia.package.version "570.133.07";
      message = "RTX 5070 Ti Laptop requires NVIDIA's open kernel modules and driver 570.133.07+.";
    }
  ];

  hardware.enableAllFirmware = true;
  hardware.cpu.intel.updateMicrocode = true;
  hardware.graphics.enable = true;
  boot.initrd.kernelModules = [ "xe" ];

  # Keep Intel SOF firmware, libraries and topologies from the same release.
  # v2026.09.2 includes the v2.15.1 SoundWire microphone topology fixes.
  nixpkgs.overlays = [
    (final: prev: {
      sof-firmware = prev.sof-firmware.overrideAttrs (_: {
        version = "2026.09.2";
        src = final.fetchurl {
          url = "https://github.com/thesofproject/sof-bin/releases/download/v2026.09.2/sof-bin-2026.09.2.tar.gz";
          hash = "sha256-X3vDCytcHmsNpVoz/ETit/Vq6bBpUu3N5hT1Hva5Q+E=";
        };
        postInstall = ''
          install -Dm644 LICENCE.Intel $out/share/licenses/sof-firmware/LICENCE.Intel
          install -Dm644 LICENCE.NXP $out/share/licenses/sof-firmware/LICENCE.NXP
        '';
      });
    })
  ];

  # The normal 1amp topology describes an amplifier bus, not one speaker.
  # No forced topology, Windows-seeded amp state or extracted OEM DSP blobs.
  boot.extraModulePackages = [ rt1320 msiEc dgpuDnotifier ];
  # Fan curves stay with the firmware; shift_mode and super_battery follow the
  # power profile (power-profile-apply). Unknown EC firmware revisions remain
  # rejected by the driver's allowlist.
  boot.kernelModules = [ "msi-ec" "msi-dgpu-dnotifier" ];

  # BIOS "Native ASPM" hands ASPM to the OS (FADT no longer forbids it) and the
  # firmware stops programming links itself. powersupersave enables L1 + L1.1 +
  # L1.2 wherever both ends support it; the dGPU root port has no ASPM, so only
  # the Ethernet link, the NVMe drives (vmd sets them anyway) and Type-C PCIe
  # devices are affected.
  boot.kernelParams = [ "pcie_aspm.policy=powersupersave" ];

  # Hybrid/iGPU MUX mode: PRIME IDs must match lspci on the installed machine.
  hardware.nvidia = {
    open = true;
    prime = {
      intelBusId = "PCI:0:2:0";
      nvidiaBusId = "PCI:1:0:0";
    };
  };
  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNEL=="card[0-9]*", KERNELS=="0000:00:02.0", SYMLINK+="dri/igpu"
    # Let idle PCI devices suspend, including the unused Ethernet controller.
    ACTION=="add|bind", SUBSYSTEM=="pci", TEST=="power/control", ATTR{power/control}="auto"
    # r8169 disables ASPM L1 (and with it L1.x) unless the chip carries Realtek's
    # "ASPM safe" flag, which this one lacks; under BIOS-owned ASPM its link ran
    # L1 + L1.2 without issue. Undo that after probe. PCI-PM substates only
    # apply while both ports are in D0, so hold the device awake for the writes.
    ACTION=="bind", SUBSYSTEM=="pci", ATTR{vendor}=="0x10ec", ATTR{device}=="0x8125", ATTR{power/control}="on", ATTR{link/l1_aspm}="1", ATTR{link/l1_1_aspm}="1", ATTR{link/l1_2_aspm}="1", ATTR{link/l1_1_pcipm}="1", ATTR{link/l1_2_pcipm}="1", ATTR{power/control}="auto"
    # Charger swaps don't always raise an EC D-Notifier query; re-apply the cap.
    ACTION=="change", SUBSYSTEM=="power_supply", KERNEL=="ADP1", RUN+="${pkgs.systemd}/bin/systemctl start --no-block power-profile-apply.service"
  '';

  # iGPU cap in power-saver: during windowed YouTube the uncapped GT averaged
  # ~1300 MHz (and sat at 2500 in one session); capped at 1200: -1.2 W package,
  # 786 MHz average, GT busy share unchanged, so no shortfall.
  # USB-C dGPU level: on USB-C PD power the EC drops the dGPU to D3 (30 W, P8 at
  # 180 MHz) once it draws ~27 W; msi-dgpu-dnotifier replaces worse levels with
  # usbc_level. Battery and barrel power are untouched (hosts/horizon/NOTES.md).
  #
  # power-profiles-daemon has no hooks, but it atomically rewrites state.ini on
  # every profile change: the path unit re-runs the oneshot, and the oneshot also
  # runs whenever power-profiles-daemon starts.
  systemd.services.power-profile-apply = {
    description = "Apply hardware settings for the active power profile";
    wantedBy = [ "power-profiles-daemon.service" ];
    after = [ "power-profiles-daemon.service" "systemd-modules-load.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe profileApply;
    };
  };
  # While power-profile-apply holds the raised CPU limit, rebuilds and D-Bus
  # activation must not start thermald underneath it.
  systemd.services.thermald.unitConfig.ConditionPathExists =
    lib.mkIf thermald "!${thermaldPaused}";
  systemd.paths.power-profile-apply = {
    wantedBy = [ "paths.target" ];
    pathConfig.PathChanged = "/var/lib/power-profiles-daemon/state.ini";
  };
  # GuC may drop user frequency limits across suspend; the dGPU misses
  # D-Notifier events while powered off.
  powerManagement.resumeCommands = ''
    ${lib.getExe profileApply}
  '';
  # Runs once suspend.target is reached, i.e. after resume, alongside the
  # resume commands above.
  hardware.cpu.x86.msr.enable = true;
  systemd.services.resume-clock-probe = {
    description = "Log CPU clock limits for 2 min after resume";
    wantedBy = [ "suspend.target" ];
    after = [ "suspend.target" ];
    serviceConfig = {
      Type = "exec";
      ExecStart = lib.getExe clockProbe;
    };
  };

  # Speaker EQ, measured with a Samson G-Track Pro (omni, ~55 cm, 5 positions +
  # per-channel; ~/speaker-cal) and fitted to: flat 1-8 kHz, slight low-mid lift.
  # Tames the ~600 Hz resonance and fills the 300-400 / 800 Hz / 2.6 kHz dips.
  # The amps run in DSP bypass (no speaker protection), so: 4th-order high-pass
  # at 170 Hz, total boost capped at +4 dB and fully offset by the preamp, i.e.
  # no frequency ever gets more drive than it could without EQ.
  #
  # Psychoacoustic bass ahead of the EQ: the speakers produce nothing below
  # ~250 Hz, so bass (40-150 Hz) is hard-clipped into a square wave (odd
  # harmonics at 1/3, 1/5, 1/7 ...), scaled by the bass envelope so harmonics
  # track the bass level, band-limited to 280 Hz-1 kHz and mixed in. A 70 Hz note
  # lands at 350/490/630 Hz, where the speakers play; the ear infers the
  # fundamental. Amount 0.8 by ear (1.0 starts to buzz).
  #
  # A WirePlumber smart filter on the Speaker sink: streams to the speakers pass
  # through it; headphone/HDMI/USB routing and default-sink switching are unchanged.
  # The graph is mono; filter-chain runs one copy per channel.
  services.pipewire.extraConfig.pipewire."60-speaker-eq"."context.modules" =
    let
      node = name: label: control: { type = "builtin"; inherit name label control; };
      biquad = name: label: freq: node name label { Freq = freq; Q = 0.707; };
      linear = name: mult: node name "linear" { Mult = mult; Add = 0.0; };
    in
    [
      {
        name = "libpipewire-module-filter-chain";
        flags = [ "nofail" ];
        args = {
          "node.description" = "Speaker EQ";
          "media.name" = "Speaker EQ";
          "filter.graph" = {
            nodes = [
              (node "split" "copy" { })
              # bass band that drives the harmonic generator
              (biquad "lp1" "bq_lowpass" 150.0)
              (biquad "lp2" "bq_lowpass" 150.0)
              (biquad "hp" "bq_highpass" 40.0)
              # envelope: |x| smoothed at 12 Hz
              (node "env" "abs" { })
              (biquad "envlp1" "bq_lowpass" 12.0)
              (biquad "envlp2" "bq_lowpass" 12.0)
              # square wave: x1000 (linear Mult caps at 10) then clamp to +-1
              (linear "drive1" 10.0)
              (linear "drive2" 10.0)
              (linear "drive3" 10.0)
              (node "sq" "clamp" { Min = -1.0; Max = 1.0; })
              (node "shape" "mult" { })
              # keep only harmonics the speakers can play
              (biquad "hhp1" "bq_highpass" 280.0)
              (biquad "hhp2" "bq_highpass" 280.0)
              (biquad "hlp" "bq_lowpass" 1000.0)
              (linear "amount" 0.8)
              (node "mix" "mixer" { "Gain 1" = 1.0; "Gain 2" = 1.0; })
              {
                type = "builtin";
                name = "eq";
                label = "param_eq";
                config.filters = [
                  { type = "bq_highshelf"; freq = 0.0; q = 1.0; gain = -4.54; } # preamp
                  { type = "bq_highpass"; freq = 170.0; q = 0.707; gain = 0.0; }
                  { type = "bq_highpass"; freq = 170.0; q = 0.707; gain = 0.0; }
                  { type = "bq_peaking"; freq = 330.0; q = 1.2; gain = 4.0; }
                  { type = "bq_peaking"; freq = 568.0; q = 0.7; gain = 3.02; }
                  { type = "bq_peaking"; freq = 593.8; q = 2.28; gain = -10.0; }
                  { type = "bq_peaking"; freq = 792.4; q = 3.5; gain = 4.0; }
                  { type = "bq_peaking"; freq = 1190.7; q = 3.5; gain = -4.39; }
                  { type = "bq_peaking"; freq = 2611.2; q = 3.5; gain = 3.31; }
                  { type = "bq_peaking"; freq = 4376.3; q = 2.05; gain = -2.27; }
                ];
              }
            ];
            links = map (l: { output = builtins.elemAt l 0; input = builtins.elemAt l 1; }) [
              [ "split:Out" "mix:In 1" ]
              [ "split:Out" "lp1:In" ]
              [ "lp1:Out" "lp2:In" ]
              [ "lp2:Out" "hp:In" ]
              [ "hp:Out" "env:In" ]
              [ "hp:Out" "drive1:In" ]
              [ "env:Out" "envlp1:In" ]
              [ "envlp1:Out" "envlp2:In" ]
              [ "drive1:Out" "drive2:In" ]
              [ "drive2:Out" "drive3:In" ]
              [ "drive3:Out" "sq:In" ]
              [ "sq:Out" "shape:In 1" ]
              [ "envlp2:Out" "shape:In 2" ]
              [ "shape:Out" "hhp1:In" ]
              [ "hhp1:Out" "hhp2:In" ]
              [ "hhp2:Out" "hlp:In" ]
              [ "hlp:Out" "amount:In" ]
              [ "amount:Out" "mix:In 2" ]
              [ "mix:Out" "eq:In 1" ]
            ];
            inputs = [ "split:In" ];
            outputs = [ "eq:Out 1" ];
          };
          "audio.channels" = 2;
          "audio.position" = [ "FL" "FR" ];
          "capture.props" = {
            "node.name" = "effect_input.speaker_eq";
            "media.class" = "Audio/Sink";
            "filter.smart" = true;
            "filter.smart.name" = "speaker-eq";
            "filter.smart.target"."node.name" =
              "alsa_output.pci-0000_00_1f.3-platform-sof_sdw.HiFi__Speaker__sink";
          };
          "playback.props" = {
            "node.name" = "effect_output.speaker_eq";
            "node.passive" = true;
            "stream.dont-remix" = true;
          };
        };
      }
    ];
}
