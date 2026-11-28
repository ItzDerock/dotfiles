{ config, pkgs, inputs, outputs, lib, ... }:
let
  secrets = import ../../secrets.nix;

  dsdtPatch = pkgs.runCommand "dsdt-patch.cpio" {
    nativeBuildInputs = [ pkgs.cpio ];
  } ''
    mkdir -p kernel/firmware/acpi
    cp ${../../assets/dsdt/960XFH.aml} kernel/firmware/acpi/dsdt.aml   
    find kernel | cpio -H newc -o --reproducible > $out
  '';
in
{
  imports =
    [
      # Include the results of the hardware scan.
      inputs.home-manager.nixosModules.home-manager
      ../../nixos
      ./hardware-configuration.nix
    ];

  home-manager = {
    extraSpecialArgs = {
      inherit inputs outputs;
      host = "galaxy";
    };
    users = {
      derock = import ../../home-manager/home.nix;
    };
  };

  # Bootloader.
  boot.initrd.luks.devices."luks-b2c00540-b801-4ae1-bb27-7f5dfaae4194".device = "/dev/disk/by-uuid/b2c00540-b801-4ae1-bb27-7f5dfaae4194";
  networking.hostName = "derock-nix"; # Define your hostname.

  hardware.enableAllFirmware = true;
  hardware.cpu.intel.updateMicrocode = true;

  # Stable symlink for the iGPU's DRM node. The kernel-assigned card1/card2
  # ordering races between i915 and nvidia at boot, and Aquamarine parses
  # AQ_DRM_DEVICES as a colon-separated list (so /dev/dri/by-path/... is
  # unusable because the PCI slot itself contains colons).
  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNEL=="card[0-9]*", KERNELS=="0000:00:02.0", SYMLINK+="dri/igpu"
  '';

  # Enable networking
  networking.networkmanager = {
    enable = true;
    wifi = {
      powersave = true;
      # backend = "iwd";
    };
  };

  # KDE Connect
  networking.firewall = {
    allowedTCPPortRanges = [ { from = 1714; to = 1764; } ];
    allowedUDPPortRanges = [ { from = 1714; to = 1764; } ];
    trustedInterfaces = [ "virbr0" ]; # qemu
  };

  # power saving
  boot.extraModprobeConfig = ''
    options iwlwifi power_save=1
    options iwlmvm power_scheme=3
    options iwlwifi uapsd_disable=0
  '';
  boot.kernelParams = [
    "pcie_aspm=force"
    # Kernel 7.1 regressed i915 eDP backlight selection. This panel advertises
    # Intel's proprietary DPCD backlight interface (DPCD 0x340=01, NITS cap +
    # SDR-AUX cap set) but has no HDR static metadata in its EDID and lacks the
    # VESA DP_EDP_BACKLIGHT_AUX_ENABLE_CAP bit. 7.1's stricter gates
    # (intel_dp_aux_supports_hdr_backlight requires EDID HDR metadata;
    # check_if_vesa_backlight_possible requires AUX_ENABLE) reject BOTH AUX paths,
    # so it falls back to native PWM -- which this panel ignores (brightness is
    # on/off only). FORCE_INTEL (=3) is the only value that bypasses the HDR
    # metadata gate and selects the Intel interface, restoring granular dimming.
    "i915.enable_dpcd_backlight=3"
  ];

  boot.kernel.sysctl = {
    "net.ipv4.tcp_mtu_probing" = 1;
  };

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "en_US.UTF-8";
    LC_IDENTIFICATION = "en_US.UTF-8";
    LC_MEASUREMENT = "en_US.UTF-8";
    LC_MONETARY = "en_US.UTF-8";
    LC_NAME = "en_US.UTF-8";
    LC_NUMERIC = "en_US.UTF-8";
    LC_PAPER = "en_US.UTF-8";
    LC_TELEPHONE = "en_US.UTF-8";
    LC_TIME = "en_US.UTF-8";
  };

  # Experimental features
  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  # Configure keymap in X11
  services.xserver.xkb = {
    layout = "us";
    variant = "";
  };

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.extraGroups.plugdev = { };
  users.users.derock = {
    isNormalUser = true; description = "Derock";
    extraGroups = [ "networkmanager" "wheel" "dialout" "storage" "plugdev" "libvirtd" ];
    packages = with pkgs; [ ];
  };

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  services.tailscale.enable = true;
  services.flatpak.enable = true;

  # SeaDrive uses the unprivileged user's mount via the fusermount3 wrapper.
  programs.fuse.enable = true;

  # dm.lemurs.enable = true;
  wm.hyprland = {
    enable = true;
    debug.enable = false;
  };

  rockcfg = {
    greeter.enable = true;
    onepass.enable = true;
    syncthing.enable = true;
    printing.enable = true;
    power.enable = true;
    laptop = {
      enable = true;
      samsung_960XFH = true;
    };
    wireplumber.enable = true;
    nvidia.enable = true;
    vpn.wireguard.enable = true;
    instantreplay.enable = true;
    docker = {
      enable = true;
      nvidia = true;
    };
    networking.enable = true;
    network-shares.enable = true;
    embedded-dev.enable = true;

    duke = {
      enable = true;
      netid = secrets.duke-netid;
    };

    hardware = {
      sharge.enable = true;
    };
  };

  # Preserve mixer settings, then unmute alsamixer's S/PDIF (0) switch.
  # This hardware control is not exposed by pavucontrol.
  hardware.alsa.enablePersistence = true;
  systemd.services.alsa-store.serviceConfig.ExecStartPost =
    "${pkgs.alsa-utils}/bin/amixer -c sofhdadsp sset IEC958,0 unmute";

  # List packages installed in system profile. To search, run:
  # $ nix search wget
  environment.systemPackages = with pkgs; [
    vim
    tmux
    git
    powertop
    firefox
    foot
    libgccjit
    mesa
    linuxPackages.v4l2loopback
    btop.withoutGpu
    sbctl
    openfreebuds
    dnsmasq
  ];

  # Waydroid's crash recovery aborts host FUSE connections, disconnecting SeaDrive.
  virtualisation.waydroid.enable = false;
  powerManagement.enable = true;

  boot = {
    # The stock kernel ships CONFIG_SAMSUNG_GALAXYBOOK=m since 6.14.
    kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-latest-lto-x86_64-v3;

    kernelModules = [
      "v4l2loopback"
      "acpi_call"
    ];
    extraModulePackages = [ config.boot.kernelPackages.acpi_call ];

    kernel.sysctl."kernel.sysrq" = 438;
    kernel.sysctl."kernel.panic" = 60;
  };

  # throttled is deliberately NOT enabled. It exists to work around Lenovo's
  # BD PROCHOT bug, which this machine does not have, and its stock [BATTERY]
  # profile rewrites MSR_PKG_POWER_LIMIT to PL1=29W/PL2=44W every 30s --
  # overriding the platform's own DPTF limits and pinning battery draw high.
  # Outside GameMode, leave package power to thermald + the DPTF participant.
  # The Samsung module temporarily holds MMIO PL1 at 30 W while gaming.

  # more intel stuff
  hardware.graphics = {
    extraPackages = with pkgs; [
      mesa
      intel-ocl
    ];
  };

  hardware.ipu6 = {
    enable = true;
    platform = "ipu6ep";
  };

  # Update format to YUY2
  services.v4l2-relayd.instances.ipu6 = {
    input = {
      width = 1280;
      height = 720;
      format = "nv12";
    };
  };

  boot = {
    bootspec.enableValidation = true;

    initrd = {
      availableKernelModules = [ "tpm_tis" ];

      luks.devices = {
        # ROOT Partition (nvme1n1p2)
        "luks-42c869fb-4b43-44c5-97ff-136cb326054c" = {
          crypttabExtraOpts = [ "tpm2-device=auto" ];
        };

        # SWAP Partition (nvme1n1p3)
        "luks-b2c00540-b801-4ae1-bb27-7f5dfaae4194" = {
          crypttabExtraOpts = [ "tpm2-device=auto" ];
        };
      };

      # prepend = [ "${dsdtPatch}" ];
    };

    loader = {
      systemd-boot.enable = lib.mkForce false;
      grub.enable = false;
      efi.canTouchEfiVariables = true;
      efi.efiSysMountPoint = "/boot";
    };

    lanzaboote = {
      enable = true;
      pkiBundle = "/var/lib/sbctl";
    };
  };

  services.fprintd.enable = true;
  
  virtualisation.libvirtd = {
    enable = true;
    qemu.vhostUserPackages = with pkgs; [ virtiofsd ];
  };
  programs.virt-manager.enable = true;

  # vpn
  programs.throne = {
    enable = true;
    tunMode.enable = true;
  };

  system.stateVersion = "23.11"; # dont change me
}
