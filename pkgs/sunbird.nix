{
  lib,
  appimageTools,
  fetchurl,
  makeDesktopItem,
  runtimeShell,
}:
let
  pname = "sunbird";
  version = "2026.12.01.1802-1bd40df";
  src = fetchurl {
    url = "https://dl.redeem.saarland/desktop/gbd95647/linux-x64.AppImage";
    hash = "sha256-jEy1dz406NXFEW2OghzMUebBl4Y2cE8hQ2AGNhQrBZw=";
  };
  contents = appimageTools.extract { inherit pname version src; };
  # Upstream publishes this binary at a rolling URL; update its hash and version together.
  loader = fetchurl {
    url = "https://assets.sunbird.tools/plugins/libphoenix-linux-x86_64.so";
    hash = "sha256-P6vugQ9/VkvxrgKT/TL6ifpOZ9eROWpzWddtfGAPHvI=";
  };
  desktop = makeDesktopItem {
    name = "sunbird";
    desktopName = "Sunbird";
    comment = "Discord Phoenix with Sunbird";
    exec = "sunbird %U";
    icon = pname;
    startupWMClass = "com.discord.libdiscord";
    categories = [ "Network" "InstantMessaging" ];
    mimeTypes = [ "x-scheme-handler/discord" ];
  };
  gateDesktop = makeDesktopItem {
    name = "sunbird-gate-only";
    desktopName = "Sunbird (access gate only)";
    comment = "Discord Phoenix without the experimental plugin runtime";
    exec = "sunbird-gate-only %U";
    icon = pname;
    startupWMClass = "com.discord.libdiscord";
    categories = [ "Network" "InstantMessaging" ];
  };
in
appimageTools.wrapType2 {
  inherit pname version src;

  extraPkgs = pkgs: [ pkgs.libva ];
  # Inject only inside the FHS environment, not into bubblewrap or the host shell.
  profile = ''
    export LD_PRELOAD="${loader}''${LD_PRELOAD:+:$LD_PRELOAD}"
  '';

  extraInstallCommands = ''
    install -Dm644 ${contents}/com.discord.libdiscord.png "$out/share/pixmaps/sunbird.png"
    mkdir -p "$out/share/applications"
    cp ${desktop}/share/applications/*.desktop ${gateDesktop}/share/applications/*.desktop "$out/share/applications/"
    cat > "$out/bin/sunbird-gate-only" <<EOF
    #!${runtimeShell}
    export SUNBIRD_GATE_ONLY=1
    exec "$out/bin/sunbird" "\$@"
    EOF
    chmod +x "$out/bin/sunbird-gate-only"
  '';

  meta = {
    description = "Discord Phoenix native alpha client with the Sunbird unlocker and plugin runtime";
    homepage = "https://sunbird.tools/";
    license = lib.licenses.unfree;
    platforms = [ "x86_64-linux" ];
    mainProgram = "sunbird";
  };
}
