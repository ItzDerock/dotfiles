{ lib, osConfig, ... }:
let
  # false when the MUX hands the display to the dGPU (horizon, gpu-mode dgpu)
  offload = !osConfig.rockcfg.nvidia.primary;
  secrets = import ../../secrets.nix;
in
{
  # Custom firefox wrapper that runs it on dGPU
  xdg.desktopEntries.firefox-discrete = {
    name = "Firefox Discrete";
    genericName = "Web Browser";
    exec = "nvidia-offload firefox %U";
    terminal = false;
    categories = [ "Application" "Network" "WebBrowser" ];
    mimeType = [ "text/html" "text/xml" ];
  };

  home.sessionVariables = lib.mkIf offload {
    AQ_DRM_DEVICES = "/dev/dri/igpu";
  };

  # Keep Discord's media engine off the offload dGPU (see pkgs/sunbird.nix).
  nixpkgs.overlays = lib.mkAfter [
    (_final: prev: { sunbird = prev.sunbird.override { hideNvidiaCodecs = offload; }; })
  ];

  # configure winapps
  # rockcfg.winapps = {
  #   enable = true;
  #   rdp_password = secrets.winapps.rdp_password;
  # };

  # wayland.windowManager.hyprland.settings = {
  #   # monitors
  #   monitor = [
  #     "eDP-1,highrr,auto,1"
  #   ];
  # };
}
