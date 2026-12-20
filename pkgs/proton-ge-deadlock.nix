{
  lib,
  mkProtonBinDerivation,
  fetchzip,
}:
mkProtonBinDerivation (finalAttrs: {
  pname = "proton-ge-deadlock";
  version = "GE-Proton11-19-deadlock";
  steamDisplayName = "GE-Proton-Deadlock";

  variants.x86_64-linux = {
    toolName = finalAttrs.version;
    src = fetchzip {
      url = "https://github.com/BP602/proton-ge-deadlock/releases/download/${finalAttrs.version}/${finalAttrs.version}.tar.gz";
      hash = "sha256-OiP5J5c+JN/pmRQLJZuku2flTTVMS44bh6w7mD5IT4g=";
    };
  };

  meta = {
    description = "GE-Proton with Wine and Steam client optimizations for Deadlock";
    homepage = "https://github.com/BP602/proton-ge-deadlock";
    license = with lib.licenses; [ bsd3 lgpl21Plus ];
  };
})
