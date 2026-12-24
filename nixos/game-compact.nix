{ lib, pkgs, config, ... }:
with lib;
let
  cfg = config.rockcfg.gaming.compactOnStart;
  systemctl = "${pkgs.systemd}/bin/systemctl";
  unit = "game-compact-memory.service";
in
{
  options.rockcfg.gaming.compactOnStart.enable =
    mkEnableOption "compacting memory when GameMode starts, so any game's heap can fault in as huge pages";

  # THP is `always` with defrag=defer+madvise: a fault gets a 2 MiB page only if
  # a free 2 MiB block already exists, and never compacts for one. After days of
  # uptime and suspends few remain (10-106 MiB of 15 GiB free on 2026-12-18), so
  # games load mostly as 4 KiB pages. Compacting at launch, while the game is
  # still loading, gives its heap free blocks to fault into.
  config = mkIf cfg.enable {
    programs.gamemode = {
      enable = true;
      # --no-block: GameMode runs start hooks before the game continues.
      settings.custom.start = [ "${systemctl} --no-ask-password --no-block start ${unit}" ];
    };

    systemd.services.game-compact-memory = {
      description = "Compact memory for a starting game";
      serviceConfig.Type = "oneshot";
      script = "echo 1 > /proc/sys/vm/compact_memory";
    };

    # GameMode hooks run as the user.
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "${unit}" &&
            action.lookup("verb") == "start" &&
            subject.isInGroup("wheel")) {
          return polkit.Result.YES;
        }
      });
    '';
  };
}
