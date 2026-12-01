{ lib, kernel, kernelModuleMakeFlags, fetchurl, ... }:

# Rebuild only the affected codec, keeping the CachyOS kernel/cache intact.
kernel.stdenv.mkDerivation {
  pname = "msi-stealth-rt1320";
  version = kernel.version;
  src = kernel.src;

  unpackPhase = ''
    runHook preUnpack
    mkdir -p sound/soc/codecs drivers/soundwire
    cp "$src"/sound/soc/codecs/{rt1320-sdw.c,rt1320-sdw.h,rt-sdw-common.h} sound/soc/codecs/
    cp "$src"/drivers/soundwire/bus.h drivers/soundwire/
    chmod -R u+w sound
    runHook postUnpack
  '';

  # Realtek's board-scoped DSP-bypass test patch; cold-boot playback confirmed,
  # but volume scaling, sound quality and suspend/resume remain experimental.
  # https://github.com/thesofproject/linux/issues/5925#issuecomment-6818435431
  patches = [
    (fetchurl {
      url = "https://github.com/user-attachments/files/34736214/0001-ASoC-rt1320-sdw-use-ACPI-SDCA-init-table-on-MSI-MS-2.patch";
      hash = "sha256-z6QucTwTdOsZGsdphHRhn4m6BAsp7SJs9mJrYAkcBa0=";
    })
  ];

  nativeBuildInputs = kernel.moduleBuildDependencies;
  hardeningDisable = [ "pic" "format" ];
  makeFlags = kernelModuleMakeFlags ++ [
    "-C" "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(NIX_BUILD_TOP)/sound/soc/codecs"
  ];
  postPatch = ''
    cat > sound/soc/codecs/Makefile <<'EOF'
    obj-m += snd-soc-rt1320-sdw.o
    snd-soc-rt1320-sdw-y := rt1320-sdw.o
    EOF
  '';
  buildFlags = [ "modules" ];
  installPhase = ''
    runHook preInstall
    # depmod prioritizes updates/ over the kernel's unpatched codec.
    install -Dm644 sound/soc/codecs/snd-soc-rt1320-sdw.ko \
      "$out/lib/modules/${kernel.modDirVersion}/updates/snd-soc-rt1320-sdw.ko"
    runHook postInstall
  '';
  enableParallelBuilding = true;

  meta = {
    description = "RT1320 ACPI initialization workaround for MSI MS-2631 speakers";
    homepage = "https://github.com/thesofproject/linux/issues/5925";
    license = lib.licenses.gpl2Only;
    platforms = [ "x86_64-linux" ];
  };
}
