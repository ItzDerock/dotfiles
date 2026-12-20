{ lib, pkgs, config, ... }:
with lib;
let
  cfg = config.rockcfg.gaming.cpuIdleLimit;
  systemctl = "${pkgs.systemd}/bin/systemctl";
  unit = "game-cpu-idle-limit.service";
in
{
  options.rockcfg.gaming.cpuIdleLimit = {
    enable = mkEnableOption "limiting idle states on the game's cores while GameMode is active";
    cpus = mkOption {
      type = types.listOf types.ints.unsigned;
      example = [ 0 1 2 3 ];
      description = "CPUs whose idle states are limited.";
    };
    maxExitLatencyUs = mkOption {
      type = types.ints.unsigned;
      default = 1;
      description = "Idle states with a longer exit latency than this are disabled.";
    };
  };

  # The game's threads hand work back and forth many times per frame, and each
  # P-core dropped into C1E ~3000 times/s and C6S/C10 ~860 times/s. Disabling
  # C1E/C6S/C10 on P-cores 0-3 (only POLL and C1, 1 us, left): +6.8% fps in 4/4
  # interleaved pairs; disabling only C6S/C10: -1.1%. Cache misses and IPC were
  # unchanged (hosts/horizon/NOTES.md). Costs idle power, so only while gaming.
  config = mkIf cfg.enable {
    programs.gamemode = {
      enable = true;
      settings.custom = {
        start = [ "${systemctl} --no-ask-password start ${unit}" ];
        end = [ "${systemctl} --no-ask-password stop ${unit}" ];
      };
    };

    systemd.services.game-cpu-idle-limit = {
      description = "Limit idle states on gaming cores while gaming";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "game-cpu-idle-limit";
        RuntimeDirectoryMode = "0700";
      };
      script = ''
        saved="$RUNTIME_DIRECTORY/saved"
        : > "$saved"
        for cpu in ${concatMapStringsSep " " toString cfg.cpus}; do
          for state in /sys/devices/system/cpu/cpu$cpu/cpuidle/state*; do
            if [ "$(cat "$state/latency")" -gt ${toString cfg.maxExitLatencyUs} ]; then
              printf '%s %s\n' "$state/disable" "$(cat "$state/disable")" >> "$saved"
              echo 1 > "$state/disable"
            fi
          done
        done
      '';
      # ExecStopPost also runs after a failed start.
      postStop = ''
        if [ -f "$RUNTIME_DIRECTORY/saved" ]; then
          while read -r path value; do
            echo "$value" > "$path"
          done < "$RUNTIME_DIRECTORY/saved"
        fi
      '';
    };

    # A gamemoded crash/logout must not leave the cores limited.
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
