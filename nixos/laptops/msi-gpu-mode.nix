# Display MUX switching for the MSI Stealth 16 AI+ (MS-2631). The MUX only
# changes at boot, and in discrete mode the firmware disables the iGPU, so each
# mode needs its own configuration:
#   gpu-mode dgpu     dGPU drives the panel; reboots into the dgpu specialisation
#   gpu-mode hybrid   back to PRIME offload and the normal configuration
#   gpu-mode status
# The boot default follows the mode until it is switched back. How the firmware
# side works: hosts/horizon/NOTES.md. Fallback: BIOS setup, "MSI VGA MODE".
{ pkgs, lib, ... }:
let
  gpu-mode = pkgs.writers.writePython3Bin "gpu-mode" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../../pkgs/msi-gpu-mode.py);
in
{
  environment.systemPackages = [ gpu-mode ];
  # Provides the WMI methods gpu-mode uses to reach the EC.
  boot.kernelModules = [ "msi-wmi-platform" ];

  specialisation.dgpu.configuration = {
    # Sorts after the normal entries ("lanza"), so loader.conf's `nixos-*`
    # never picks this one by itself.
    boot.lanzaboote.sortKey = "lanza-dgpu";
    # `nh os switch` stays in the specialisation named here.
    environment.etc."specialisation".text = "dgpu";

    # Also drops PRIME offload, RTD3, AQ_DRM_DEVICES and iHD.
    rockcfg.nvidia.primary = true;
    # nvidia.nix ties this to offload; the CPU/GPU power budget is shared here too.
    hardware.nvidia.dynamicBoost.enable = lib.mkForce true;

    # Steam launch options and desktop entries call nvidia-offload.
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "nvidia-offload" ''exec "$@"'')
    ];
  };
}
