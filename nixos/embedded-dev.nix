{
  lib,
  pkgs,
  config,
  outputs,
  ...
}:
with lib;
let
  cfg = config.rockcfg.embedded-dev;
in
{
  options.rockcfg.embedded-dev = {
    enable = mkEnableOption "Embedded development tools/udev rules";
  };

  config = mkIf cfg.enable {
    services.udev.packages = [
      pkgs.platformio-core.udev
      pkgs.probe-rs-tools
      # outputs.packages.${pkgs.stdenv.hostPlatform.system}.probe-rs-rules
    ];
  };
}
