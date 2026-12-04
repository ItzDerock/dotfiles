# galaxy's NVMe is being moved intact; these UUIDs intentionally stay unchanged.
{ lib, modulesPath, ... }:
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  # vmd: MSI ships Intel VMD/RST enabled; NVMe drives sit behind it.
  boot.initrd.availableKernelModules = [ "xhci_pci" "thunderbolt" "vmd" "nvme" "usbhid" "tpm_tis" ];
  boot.kernelModules = [ "kvm-intel" ];

  fileSystems."/" = {
    device = "/dev/disk/by-uuid/0a14a108-9dbd-46ee-8c09-85ce699ca15b";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/D121-55A0";
    fsType = "vfat";
  };

  # TPM2 unlock (PCR 7: Secure Boot state and keys), passphrase as fallback.
  # Enroll this machine's TPM with systemd-cryptenroll; galaxy's slots can't unlock here.
  boot.initrd.luks.devices = {
    "luks-42c869fb-4b43-44c5-97ff-136cb326054c" = {
      device = "/dev/disk/by-uuid/42c869fb-4b43-44c5-97ff-136cb326054c";
      crypttabExtraOpts = [ "tpm2-device=auto" ];
    };
    "luks-b2c00540-b801-4ae1-bb27-7f5dfaae4194" = {
      device = "/dev/disk/by-uuid/b2c00540-b801-4ae1-bb27-7f5dfaae4194";
      crypttabExtraOpts = [ "tpm2-device=auto" ];
    };
  };
  swapDevices = [ { device = "/dev/disk/by-uuid/711dedc0-6447-4e74-a8dd-5319c9463afe"; } ];

  networking.useDHCP = lib.mkDefault true;
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
