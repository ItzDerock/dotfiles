{ lib, kernel, kernelModuleMakeFlags, ... }:

kernel.stdenv.mkDerivation {
  pname = "msi-dgpu-dnotifier";
  version = kernel.version;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Kbuild ./msi-dgpu-dnotifier.c ];
  };

  nativeBuildInputs = kernel.moduleBuildDependencies;
  hardeningDisable = [ "pic" "format" ];
  makeFlags = kernelModuleMakeFlags ++ [
    "-C" "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "INSTALL_MOD_PATH=$(out)"
  ];
  preBuild = ''makeFlagsArray+=("M=$PWD")'';
  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];

  meta = {
    description = "Cap the MSI MS-2631 dGPU D-Notifier level on USB-C power";
    license = lib.licenses.gpl2Only;
    platforms = [ "x86_64-linux" ];
  };
}
