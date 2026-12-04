{ lib, ... }:
{
  # MSI True Color (Portrait Displays) "native" profile from the factory Windows
  # install: the panel's measured primaries and tone curve with no correction.
  # The target profiles (sRGB, Display P3, ...) describe ideal primaries and rely
  # on their Windows-only MHC2 tag to correct the panel, which Hyprland ignores.
  #
  # vrr = 2 (fullscreen only): xe disables PSR whenever VRR is active ("PSR doesn't
  # work reliably with VRR enabled", intel_psr.c), and this panel has no Panel Replay.
  # PSR is what idles the display engine on a static desktop; games still get VRR.
  # Overrides whatever nwg-displays writes to monitors.lua.
  # Runs after monitors.lua; hl.monitor merges into the existing eDP-1 rule.
  wayland.windowManager.hyprland.extraConfig = lib.mkAfter ''
    hl.monitor({
      output = "eDP-1",
      icc = "${../../assets/display/horizon-truecolor-native.icm}",
      vrr = 2,
    })
  '';
}
