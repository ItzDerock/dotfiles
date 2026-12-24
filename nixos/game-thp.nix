{ lib, pkgs, config, ... }:
with lib;
let
  cfg = config.rockcfg.gaming.thpCollapse;
  systemctl = "${pkgs.systemd}/bin/systemctl";
  unit = "game-thp-collapse.service";
  collapser = pkgs.callPackage ../pkgs/game-thp-collapse { };
in
{
  options.rockcfg.gaming.thpCollapse = {
    enable = mkEnableOption "collapsing Steam games' heap into transparent huge pages while GameMode is active";
    hotFirst = mkEnableOption "prioritizing huge pages by sampled main-thread load TLB misses on Panther Lake P-cores";
    cpus = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "4-11";
      description = "CPUs for the collapse work (systemd CPUAffinity), away from the cores the game runs on.";
    };
  };

  # Most game memory faults in as 4 KiB pages on a fragmented system
  # (defrag=defer+madvise skips compaction for non-madvised memory) and
  # khugepaged is far too slow to merge it. Deadlock at a fixed spot: 37% -> 89%
  # huge-page coverage, page-walk cycles -60%, +3.9% FPS (hosts/horizon/NOTES.md).
  # Runs only while GameMode is active.
  config = mkIf cfg.enable {
    programs.gamemode = {
      enable = true;
      settings.custom = {
        start = [ "${systemctl} --no-ask-password --no-block start ${unit}" ];
        end = [ "${systemctl} --no-ask-password stop ${unit}" ];
      };
    };

    systemd.services.game-thp-collapse = {
      description = "Collapse Steam games' heap into huge pages while gaming";
      # Collapsing needs free 2 MiB blocks; let the launch compaction finish first.
      wants = mkIf config.rockcfg.gaming.compactOnStart.enable [ "game-compact-memory.service" ];
      after = mkIf config.rockcfg.gaming.compactOnStart.enable [ "game-compact-memory.service" ];
      serviceConfig = {
        ExecStart = "${collapser}/bin/game-thp-collapse${optionalString cfg.hotFirst " --hot-first"}";
        CPUAffinity = mkIf (cfg.cpus != null) cfg.cpus;
        # Remote process_madvise needs CAP_SYS_NICE; targeting another uid's
        # memory needs CAP_SYS_PTRACE; /proc/<pid>/pagemap is mode 0400 owned
        # by the game's uid, so reading it needs CAP_DAC_READ_SEARCH.
        CapabilityBoundingSet = [ "CAP_SYS_NICE" "CAP_SYS_PTRACE" "CAP_DAC_READ_SEARCH" ];
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateNetwork = true;
      };
    };

    # A gamemoded crash/logout must not leave the collapser running.
    systemd.user.services.gamemoded.serviceConfig.ExecStopPost = [
      "${systemctl} --no-ask-password stop ${unit}"
    ];

    # GameMode hooks run as the user.
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "${unit}" &&
            (action.lookup("verb") == "start" || action.lookup("verb") == "stop") &&
            subject.isInGroup("wheel")) {
          return polkit.Result.YES;
        }
      });
    '';
  };
}
