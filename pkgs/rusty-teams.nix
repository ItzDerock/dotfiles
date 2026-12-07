# Native GPUI Teams client. Any patchelf rewrite of the mold-linked binary breaks
# its relocations at load time, so run the AppImage in the FHS wrapper instead.
{
  lib,
  appimageTools,
  fetchurl,
}:
let
  pname = "rusty-teams";
  version = "0.7.0";
  src = fetchurl {
    url = "https://github.com/danieldaeschle/rusty-teams/releases/download/v${version}/rusty-teams-${version}-linux-x86_64.AppImage";
    hash = "sha256-1TBBcuqtHvi2JzW2D3Wz9bPt1lZpvbVRbFiMoczcMZo=";
  };
  contents = appimageTools.extract { inherit pname version src; };
in
appimageTools.wrapType2 {
  inherit pname version src;

  # libva: hardware video codecs; onnxruntime: background blur (dlopened by ort).
  extraPkgs = pkgs: [
    pkgs.libva
    (lib.getLib pkgs.onnxruntime)
  ];
  # Upstream only treats AppImage, /usr, /opt and Flatpak copies as packaged;
  # otherwise it offers to copy itself into ~/.local and self-update. The wrapper
  # leaves APPIMAGE empty, so point it at the pinned image, and keep AppRun from
  # writing launchers into ~/.local and the app from updating outside Nix.
  profile = ''
    export APPIMAGE=${src}
    export RUSTY_TEAMS_NO_DESKTOP_INTEGRATION=1
    export RUSTY_TEAMS_DISABLE_UPDATES=1
  '';

  extraInstallCommands = ''
    mv $out/bin/${pname} $out/bin/teams
    install -Dm644 ${contents}/usr/share/applications/rusty-teams.desktop \
      $out/share/applications/rusty-teams.desktop
    cp -r ${contents}/usr/share/icons $out/share/
  '';

  meta = {
    description = "Fast, native Microsoft Teams chat client";
    homepage = "https://github.com/danieldaeschle/rusty-teams";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "teams";
  };
}
