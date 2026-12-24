# laptop specific configuration

{ lib, pkgs, config, ... }:
with lib;
let
  cfg = config.rockcfg.laptop;
  pamExec = "${config.security.pam.package}/lib/security/pam_exec.so";

  # Exit 0 iff a lid is closed.
  lidClosed = pkgs.writeShellScript "lid-closed" ''
    for state in /proc/acpi/button/lid/*/state; do
      [[ -r $state && $(< "$state") == *closed* ]] && exit 0
    done
    exit 1
  '';
in {
  # The fingerprint reader sits on the keyboard deck, so with the lid closed
  # (docked) pam_fprintd would wait on a sensor nobody can touch. gaze already
  # aborts on a closed lid; this rule skips pam_fprintd too, straight to the
  # password. Lid open (or the check failing) leaves the stack unchanged.
  options.security.pam.services = mkOption {
    type = types.attrsOf (types.submodule ({ config, ... }: {
      # Condition in `enable`, not mkIf: mkIf on rules.auth itself would recurse.
      config.rules.auth.fprintd-lid = mkIf cfg.enable {
        enable = config.rules.auth.fprintd.enable or false;
        order = (config.rules.auth.fprintd.order or 0) - 1;
        control = "[success=1 default=ignore]";
        modulePath = pamExec;
        args = [ "quiet" "${lidClosed}" ];
      };
    }));
  };

  options.rockcfg.laptop = {
    enable = mkEnableOption "Enables Laptop related packages";
  };

  config = mkIf cfg.enable {
    environment.systemPackages = with pkgs; [ 
      brightnessctl
    ];

    hardware.graphics = {
      extraPackages = with pkgs; [ intel-media-driver ];
      extraPackages32 = with pkgs.pkgsi686Linux; [ intel-media-driver ];
    };

    # nvidia.nix sets its own when the dGPU is primary.
    environment.sessionVariables = mkIf (!config.rockcfg.nvidia.primary) {
      LIBVA_DRIVER_NAME = "iHD";
    };
  };
}
