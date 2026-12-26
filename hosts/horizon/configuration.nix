{ config, pkgs, inputs, outputs, lib, ... }:
let
  secrets = import ../../secrets.nix;
in
{
  imports = [
    inputs.home-manager.nixosModules.home-manager
    inputs.gaze.nixosModules.default
    ../../nixos
    ../../nixos/laptops/msi-stealth-16-ai.nix
    ./hardware-configuration.nix
  ];

  home-manager = {
    extraSpecialArgs = {
      inherit inputs outputs;
      host = "horizon";
    };
    users.derock = import ../../home-manager/home.nix;
  };

  networking.hostName = "horizon";
  networking.networkmanager = {
    enable = true;
    wifi.powersave = true;
  };
  networking.firewall = {
    allowedTCPPortRanges = [ { from = 1714; to = 1764; } ];
    allowedUDPPortRanges = [ { from = 1714; to = 1764; } ];
    trustedInterfaces = [ "virbr0" ];
  };

  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = lib.genAttrs [
    "LC_ADDRESS" "LC_IDENTIFICATION" "LC_MEASUREMENT" "LC_MONETARY"
    "LC_NAME" "LC_NUMERIC" "LC_PAPER" "LC_TELEPHONE" "LC_TIME"
  ] (_: "en_US.UTF-8");
  services.xserver.xkb = {
    layout = "us";
    variant = "";
  };

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nixpkgs.config.allowUnfree = true;
  users.extraGroups.plugdev = { };
  users.users.derock = {
    isNormalUser = true;
    description = "Derock";
    extraGroups = [ "networkmanager" "wheel" "dialout" "storage" "plugdev" "libvirtd" ];
  };

  services.tailscale.enable = true;
  services.flatpak.enable = true;
  programs.fuse.enable = true;
  # GE-Proton-Deadlock-Lab is experimental; see deadlock.md.
  programs.steam.extraCompatPackages = [
    pkgs.proton-ge-deadlock
    pkgs.proton-ge-deadlock-lab
  ];
  wm.hyprland = {
    enable = true;
    debug.enable = false;
  };

  rockcfg = {
    greeter.enable = true;
    onepass.enable = true;
    syncthing.enable = true;
    printing.enable = true;
    laptop.enable = true;
    wireplumber.enable = true;
    virtualSurround = {
      enable = true;
      # Razer BlackShark V3 Pro; its USB interface is plain stereo.
      target = "alsa_output.usb-Razer_Inc_BlackShark_V3_Pro_0000000000000000-00.analog-stereo";
      usb = { vendor = "1532"; product = "0577"; };
    };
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
    hardware.sharge.enable = true;
    # Game heap into huge pages while GameMode is active; collapse work on the
    # E-cores (4-11), off the P-cores (0-3) the game is pinned to. Compaction at
    # launch runs first, for this and for games the collapser doesn't target.
    gaming.compactOnStart.enable = true;
    gaming.thpCollapse = {
      enable = true;
      hotFirst = true;
      cpus = "4-11";
    };
    # Only POLL/C1 on the P-cores while GameMode is active (+6.8% fps in Deadlock).
    gaming.cpuIdleLimit = {
      enable = true;
      cpus = [ 0 1 2 3 ];
    };
  };

  # Use platform-managed limits, not galaxy's measured Samsung/i915 power caps.
  powerManagement.enable = true;
  services.thermald.enable = true;
  services.power-profiles-daemon.enable = true;
  systemd.services.docker.wantedBy = lib.mkForce [ ];
  # The lid switch ignores sleep inhibitors, and DPMS-off makes logind treat a
  # closed-lid external-monitor setup as undocked, suspending mid-task. On AC
  # leave suspend to hypridle, which respects them; on battery the lid suspends.
  services.logind.settings.Login.HandleLidSwitchExternalPower = "ignore";

  # Goodix 27c6:6090 (goodixmoc, match-on-chip). greetd stays password-only so
  # pam_gnome_keyring receives the password that unlocks the keyring; greetd's
  # PAM stack is `substack login`, so fprint is disabled on login (TTY too).
  # hyprlock reads fprintd over D-Bus itself (auth:fingerprint) in parallel with
  # PAM; pam_fprintd in its stack would block the password prompt. Declaring
  # the service also stops hyprlock falling back to /etc/pam.d/su.
  services.fprintd.enable = true;
  security.pam.services.login.fprintAuth = false;
  security.pam.services.hyprlock.fprintAuth = false;

  # Face auth for sudo and polkit only (gaze rule sits ahead of fprintd and
  # unix, both stay as fallbacks); login and hyprlock keep fingerprint/password.
  # IR only: the RGB camera (and its LED) never opens, works in the dark, and a
  # screen replay shows nothing under IR. The emitter strobes on its own
  # (alternating lit/dark frames at 400x360 GREY), so no UVC emitter driving.
  # usb:VID:PID picks the mono node regardless of v4l2loopback renumbering.
  # Enroll with `gaze add-face default`, check with `gaze test`.
  services.gaze = {
    enable = true;
    mutableConfig = false;
    pam.defaultServices = [ "sudo" "polkit-1" ];
    settings = {
      cameras = {
        rgb = "";
        ir = "usb:5986:11cc";
      };
      # IR anti-spoof classifier on top of the eye-motion check; fails closed.
      liveness.ir_model = true;
    };
  };

  environment.systemPackages = with pkgs; [
    vim tmux git powertop firefox foot libgccjit mesa btop.withoutGpu
    sbctl openfreebuds dnsmasq
  ];
  boot.kernelModules = [ "v4l2loopback" ];
  boot.extraModulePackages = [ config.boot.kernelPackages.v4l2loopback ];
  # spd5118 (DDR5 SPD hub temp sensor) fails resume with -ENXIO after suspend.
  boot.blacklistedKernelModules = [ "spd5118" ];
  boot.kernel.sysctl = {
    "net.ipv4.tcp_mtu_probing" = 1;
    "kernel.sysrq" = 438;
    "kernel.panic" = 60;
    # Not zram's usual 180: reclaim with free RAM (huge-page allocations) once
    # swapped out 3.5 GiB of Deadlock's heap; 100 weighs anon and file equally.
    "vm.swappiness" = 100;
    "vm.page-cluster" = 0;
  };

  # Desktop freezes during builds were memory thrashing, not CPU scheduling:
  # max-jobs=16 x cores=0 (all 16) ran up to 256 compilers in 30 GiB, which
  # pushed zen/Hyprland pages into dm-crypt swap and stalled input for seconds.
  nix.settings.max-jobs = 4;
  nix.settings.cores = 10;
  nix.daemonCPUSchedPolicy = "idle";
  nix.daemonIOSchedClass = "idle";
  # Builds reclaim against themselves past this instead of evicting the desktop.
  systemd.services.nix-daemon.serviceConfig.MemoryHigh = "20G";
  # Compressed RAM swap in front of the LUKS partition (priority 5 > -1).
  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };
  # Kill the cgroup under sustained pressure instead of livelocking.
  systemd.oomd = {
    enableRootSlice = true;
    enableSystemSlice = true;
    enableUserSlices = true;
  };
  # MGLRU: OOM-kill rather than evict pages used within the last second.
  systemd.tmpfiles.rules = [ "w- /sys/kernel/mm/lru_gen/min_ttl_ms - - - - 1000" ];

  # Lanzaboote signs systemd-boot and the kernels with galaxy's existing sbctl keys,
  # which moved with this NVMe. Enroll them on this machine (sbctl enroll-keys
  # --microsoft) before enabling Secure Boot in firmware.
  boot.loader = {
    systemd-boot.enable = lib.mkForce false;
    grub.enable = false;
    efi.canTouchEfiVariables = true;
    efi.efiSysMountPoint = "/boot";
  };
  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
  };
  boot.bootspec.enableValidation = true;

  virtualisation.waydroid.enable = false;
  virtualisation.libvirtd = {
    enable = true;
    qemu.vhostUserPackages = with pkgs; [ virtiofsd ];
  };
  programs.virt-manager.enable = true;
  programs.throne = {
    enable = true;
    tunMode.enable = true;
  };

  # Preserve stateful service defaults when moving galaxy's existing install.
  system.stateVersion = "23.11";
}
