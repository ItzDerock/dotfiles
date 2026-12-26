{
  pkgs,
  config,
  inputs,
  outputs,
  ...
}:
{
  imports = [
    ./nix-ld.nix
    ./embedded-dev.nix
    ./greeter.nix
    ./wm_hyprland.nix
    ./wayland.nix
    ./winboat.nix
    ./nvidia.nix
    ./power.nix
    ./laptop.nix
    ./wireplumber.nix
    ./virtual-surround.nix
    ./printing.nix
    ./vpn.nix
    ./docker.nix
    ./instant-replay.nix
    ./polkit.nix
    ./syncthing.nix
    ./1password.nix
    ./garbage.nix
    ./theme.nix
    ./network-shares.nix
    ./duke.nix
    ./networking.nix
    ./laptops/samsung-960XFH.nix
    ./hardware/razer.nix
    ./hardware/sharge.nix
    ./dolphin-extract.nix
    ./workserver.nix
    ./sunshine.nix
    ./game-thp.nix
    ./game-cpu-idle.nix
    ./game-compact.nix
  ];

  # TODO: remove me once root ca revokation propogates
  # https://emudhra.we-have-a-problem.com/
  security.pki.caCertificateBlacklist = [
    "Comodo AAA Services root"
  ];

  # Apply overlays
  nixpkgs.overlays = [
    outputs.overlays.additions
    outputs.overlays.modifications
    outputs.overlays.dolphinFix
    outputs.overlays.hyprland
    inputs.cachyos-kernel.overlays.pinned
  ];

  # Nested flake nixConfig is not inherited; enable the CachyOS kernel cache here.
  nix.settings = {
    substituters = [ "https://cache.lantian.pub/lantian" ];
    trusted-public-keys = [
      "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
    ];
  };

  # global configuration regardless of system
  fonts.fontDir.enable = true;
  fonts.enableDefaultPackages = true;
  fonts.packages = with pkgs; [
    iosevka
    font-awesome
    jetbrains-mono
    nerd-fonts.jetbrains-mono
    nerd-fonts.iosevka
    corefonts
    vista-fonts
    atkinson-hyperlegible-next
    (google-fonts.override { fonts = [ "SpaceGrotesk" ]; })
  ];

  environment.systemPackages =
    with pkgs;
    [
      cachix

      libgcc
      nix-index
      libva
      vulkan-loader
      vulkan-tools

      # basic sysadmin stuff
      jq # json parsing
      psmisc # processes
      nload # network
      wavemon # wifi
      ncdu # storage
      gparted # disks
      nvtopPackages.full # gpu

      appimage-run

      # https://github.com/NixOS/nixpkgs/issues/206378
      alsa-oss

      # additional tumbler support
      webp-pixbuf-loader # webp
      poppler_gi # adobe pdf
      evince # pdf
      ffmpegthumbnailer # videos
      ftgl # font
      libgsf # .odf
      gnome-epub-thumbnailer # .epub, .mobi
      f3d

      # utils
      pciutils
      usbutils
      lsof
      mtr
      nload
      fastfetch
    ];

  home-manager.backupFileExtension = "bak";

  # auto mount USBs
  services.devmon.enable = true;
  services.udisks2 = {
    enable = true;
    settings = {
      "udisks2.conf" = {
        defaults.defaults = "rw,exec";
      };
    };
  };

  # dbus stuff
  services.upower.enable = true;
  services.gvfs.enable = true;
  services.tumbler.enable = true;

  # bluetooth
  hardware.bluetooth = {
    enable = true;
    settings = {
      General = {
        Enable = "Source,Sink,Media,Socket";
        Experiment = true;
      };
    };
  };
  hardware.bluetooth.powerOnBoot = true;
  services.blueman.enable = true;

  # for some reason this is how you fix vulkan..
  programs.steam = {
    enable = true;
    remotePlay.openFirewall = true;
  };
  # Proton (Experimental 11) wineserver uses /dev/ntsync whenever it exists,
  # unless PROTON_NO_NTSYNC is set; otherwise it falls back to fsync.
  boot.kernelModules = [ "ntsync" ];

  # appimage
  boot.binfmt.registrations.appimage = {
    wrapInterpreterInShell = false;
    interpreter = "${pkgs.appimage-run}/bin/appimage-run";
    recognitionType = "magic";
    offset = 0;
    mask = ''\xff\xff\xff\xff\x00\x00\x00\x00\xff\xff\xff'';
    magicOrExtension = ''\x7fELF....AI\x02'';
  };

  # timezone
  services.automatic-timezoned.enable = true;
  location.provider = "geoclue2";

  nix.settings.trusted-users = [
    "root"
    "@wheel"
  ];
  nix.extraOptions = ''
    builders-use-substitutes = true
  '';

  # Limit shutdown waits while allowing services time to clean up.
  systemd.settings.Manager.DefaultTimeoutStopSec = "30s";
  systemd.user.settings.Manager.DefaultTimeoutStopSec = "30s";

  # dont wait for networkmanager on boot
  systemd.services.NetworkManager-wait-online.enable = false;

  # 3rd party nix cli
  programs.nh = {
    enable = true;
    clean.enable = true;
    clean.extraArgs = "--keep-since 30d --keep 3";
    flake = "/home/derock/NixOS/";
  };

  # udev rules
  services.udev.extraRules = ''
    SUBSYSTEM=="block", ENV{ID_FS_UUID}=="5e222bf6-e9ff-496e-9a41-3af44eb4f1b5", ENV{UDISKS_MOUNT_OPTIONS_DEFAULTS}="rw,exec,compress=zstd"
  '';
}
