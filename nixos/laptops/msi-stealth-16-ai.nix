{ config, pkgs, lib, ... }:
let
  kernelPackages = config.boot.kernelPackages;
  msiEc = kernelPackages.msi-ec.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../../patches/msi-ec-stealth-16-ai.patch ];
  });
  rt1320 = kernelPackages.callPackage ../../pkgs/msi-stealth-audio.nix { };

  # Render GT clock limits; the PCI address is fixed, card numbering is not.
  gtFreq = "/sys/bus/pci/devices/0000:00:02.0/tile0/gt0/freq0";
  igpuCapApply = pkgs.writeShellApplication {
    name = "igpu-power-saver-cap-apply";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      profile=$(busctl get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
        net.hadess.PowerProfiles ActiveProfile)
      if [ "$profile" = 's "power-saver"' ]; then
        max=1200
      else
        max=$(cat ${gtFreq}/rp0_freq)
      fi
      echo "$max" > ${gtFreq}/max_freq
    '';
  };

  # dGPU D-Notifier cap on USB-C power, per power profile. Measured on the 100 W
  # PD charger: D2 holds 40 W steadily; D1 (58.75 W) makes the EC cut the USB-C
  # input every ~5 s once the GPU passes ~44 W, so D1 is set by hand only.
  dgpuLevel = "/sys/module/msi_dgpu_dnotifier/parameters/usbc_level";
  dgpuDnotifier = kernelPackages.callPackage ../../pkgs/msi-dgpu-dnotifier { };
  dgpuLevelApply = pkgs.writeShellApplication {
    name = "dgpu-usbc-level-apply";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      profile=$(busctl get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
        net.hadess.PowerProfiles ActiveProfile)
      case "$profile" in
        's "performance"' | 's "balanced"') level=2 ;;
        *) level=0 ;;
      esac
      echo "$level" > ${dgpuLevel}
    '';
  };
in
{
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
  # Expose EC controls only; leave fan curves and performance modes to firmware.
  # Unknown EC firmware revisions remain rejected by the driver's allowlist.
  boot.kernelModules = [ "msi-ec" "msi-dgpu-dnotifier" ];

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
    # Charger swaps don't always raise an EC D-Notifier query; re-apply the cap.
    ACTION=="change", SUBSYSTEM=="power_supply", KERNEL=="ADP1", RUN+="${lib.getExe dgpuLevelApply}"
  '';

  # Cap the iGPU render GT at 1200 MHz in the power-saver profile; full range
  # otherwise. During windowed YouTube the uncapped GT averaged ~1300 MHz (and
  # sat at 2500 in one session); capped: -1.2 W package, 786 MHz average, GT
  # busy share unchanged, so no shortfall (hosts/horizon/NOTES.md).
  # power-profiles-daemon has no hooks: re-apply on every property change.
  systemd.services.igpu-power-saver-cap = {
    description = "Cap iGPU clock in the power-saver profile";
    wantedBy = [ "multi-user.target" ];
    wants = [ "power-profiles-daemon.service" ];
    after = [ "power-profiles-daemon.service" ];
    script = ''
      ${lib.getExe igpuCapApply}
      ${lib.getBin pkgs.glib}/bin/gdbus monitor --system --dest net.hadess.PowerProfiles \
        --object-path /net/hadess/PowerProfiles |
        while read -r _; do ${lib.getExe igpuCapApply}; done
    '';
    serviceConfig = {
      Restart = "always";
      RestartSec = 5;
      # leave the GPU uncapped when the service goes away
      ExecStopPost = "${pkgs.runtimeShell} -c 'cat ${gtFreq}/rp0_freq > ${gtFreq}/max_freq'";
    };
  };
  # GuC may drop user frequency limits across suspend; the dGPU misses
  # D-Notifier events while powered off.
  powerManagement.resumeCommands = ''
    ${lib.getExe igpuCapApply}
    ${lib.getExe dgpuLevelApply}
  '';

  # On USB-C PD power the EC drops the dGPU to D3 (30 W, P8 at 180 MHz) once
  # it draws ~27 W. msi-dgpu-dnotifier replaces worse levels with usbc_level:
  # performance and balanced D2 (40 W), power-saver firmware.
  # Battery and barrel power are untouched (hosts/horizon/NOTES.md).
  systemd.services.dgpu-usbc-level = {
    description = "Set the dGPU D-Notifier cap on USB-C power from the power profile";
    wantedBy = [ "multi-user.target" ];
    wants = [ "power-profiles-daemon.service" ];
    after = [ "power-profiles-daemon.service" "systemd-modules-load.service" ];
    script = ''
      ${lib.getExe dgpuLevelApply}
      ${lib.getBin pkgs.glib}/bin/gdbus monitor --system --dest net.hadess.PowerProfiles \
        --object-path /net/hadess/PowerProfiles |
        while read -r _; do ${lib.getExe dgpuLevelApply}; done
    '';
    serviceConfig = {
      Restart = "always";
      RestartSec = 5;
      # hand D-Notifier decisions back to the firmware when the service goes away
      ExecStopPost = "${pkgs.runtimeShell} -c 'echo 0 > ${dgpuLevel}'";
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
