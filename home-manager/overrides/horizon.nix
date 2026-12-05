{ lib, pkgs, osConfig, ... }:
let
  hyprlandPackage = osConfig.programs.hyprland.package;
in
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

    -- 120 Hz in power-saver, 240 Hz otherwise. 120 is inside the panel's
    -- 48-240 Hz range, so xe keeps the native timing and doubles vtotal
    -- (1776 -> 3552): a fixed mode, not VRR. Windowed YouTube: -2.0 W battery,
    -- -1.3 W package (hosts/horizon/NOTES.md).
    -- Runs at config load and, via `hyprctl eval`, from hyprland-refresh when
    -- power-profiles-daemon's ActiveProfile changes.
    function refresh_reconcile()
      local p = io.popen("${pkgs.systemd}/bin/busctl get-property net.hadess.PowerProfiles "
        .. "/net/hadess/PowerProfiles net.hadess.PowerProfiles ActiveProfile 2>/dev/null")
      local profile = p and p:read("*l")
      if p then p:close() end
      local saver = profile == 's "power-saver"'
      hl.monitor({ output = "eDP-1", mode = saver and "2560x1600@120" or "2560x1600@240.0" })
    end
    refresh_reconcile()
  '';

  systemd.user.services.hyprland-refresh = {
    Unit = {
      Description = "Panel refresh rate follows the power profile";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };

    Service = {
      ExecStart = lib.getExe (pkgs.writeShellApplication {
        name = "hyprland-refresh";
        runtimeInputs = [ hyprlandPackage pkgs.glib ];
        # 'ActiveProfile' with both quotes: ignore ActiveProfileHolds changes
        text = ''
          gdbus monitor --system --dest net.hadess.PowerProfiles \
            --object-path /net/hadess/PowerProfiles |
            while IFS= read -r line; do
              case $line in
                *"'ActiveProfile'"*) hyprctl eval "refresh_reconcile()" || true ;;
              esac
            done
        '';
      });
      Restart = "always";
      RestartSec = 5;
    };

    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };

  programs.hyprlock.settings = {
    auth.fingerprint.enabled = true;
    label = [
      {
        monitor = "";
        text = "$FPRINTPROMPT";
        color = "rgba(255, 255, 255, 0.6)";
        font_size = 14;
        font_family = "Iosevka Nerd Font";
        position = "0, -190";
        halign = "center";
        valign = "center";
      }
    ];
  };
}
