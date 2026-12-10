{ lib, kernel, kernelModuleMakeFlags, ... }:

# Rebuild only the ACPI battery driver, keeping the CachyOS kernel/cache intact.
kernel.stdenv.mkDerivation {
  pname = "acpi-battery-negated-rate";
  version = kernel.version;
  src = kernel.src;

  unpackPhase = ''
    runHook preUnpack
    mkdir -p drivers/acpi
    cp "$src"/drivers/acpi/battery.c drivers/acpi/
    chmod -R u+w drivers
    runHook postUnpack
  '';

  patches = [ ../patches/acpi-battery-negated-s16-rate.patch ];

  nativeBuildInputs = kernel.moduleBuildDependencies;
  hardeningDisable = [ "pic" "format" ];
  makeFlags = kernelModuleMakeFlags ++ [
    "-C" "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(NIX_BUILD_TOP)/drivers/acpi"
    "INSTALL_MOD_PATH=$(out)"
  ];
  postPatch = ''
    echo 'obj-m += battery.o' > drivers/acpi/Makefile
  '';
  buildFlags = [ "modules" ];
  # Kbuild installs in updates/, which depmod prefers over the in-tree module.
  installTargets = [ "modules_install" ];

  meta = {
    description = "ACPI battery driver accepting the MSI MS-2631 negated discharge rate";
    license = lib.licenses.gpl2Only;
    platforms = [ "x86_64-linux" ];
  };
}
