{ config, pkgs, lib, ... }:
let
  kernelPackages = config.boot.kernelPackages;
  msiEc = kernelPackages.msi-ec.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../../patches/msi-ec-stealth-16-ai.patch ];
  });
  rt1320 = kernelPackages.callPackage ../../pkgs/msi-stealth-audio.nix { };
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
  boot.extraModulePackages = [ rt1320 msiEc ];
  # Expose EC controls only; leave fan curves and performance modes to firmware.
  # Unknown EC firmware revisions remain rejected by the driver's allowlist.
  boot.kernelModules = [ "msi-ec" ];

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
  '';
}
