{
  lib,
  stdenvNoCC,
  appimageTools,
  buildFHSEnv,
  brotli,
  coreutils,
  discord,
  fetchurl,
  makeDesktopItem,
  runtimeShell,
  # Hide CUDA, NVENC and NVDEC from Phoenix on PRIME offload laptops. Its media
  # engine keeps a CUDA context (and so the dGPU powered) after a call or stream
  # ends; without these libraries it encodes and decodes through VA-API instead.
  hideNvidiaCodecs ? false,
}:
let
  pname = "sunbird";
  # Sunbird loader release (`loader` in https://assets.sunbird.tools/version.json).
  version = "2026.12.10.1147-771cf46b9";
  # Upstream publishes this binary at a rolling URL; update its hash and version together.
  loader = fetchurl {
    url = "https://assets.sunbird.tools/plugins/libphoenix-linux-x86_64.so";
    hash = "sha256-vwpo/y7fbVGxsEVItaSmar1DZQ8n5QAqVdc65SY+OmU=";
  };
  # The build Sunbird supports: `distros.linux-x86_64` in https://assets.sunbird.tools/discord.json.
  phoenix = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "discord-phoenix";
    version = "2.0.100825";
    src = fetchurl {
      url = "https://development.dl2.discordapp.net/distro/phoenix/development/linux/x64/${finalAttrs.version}/full.distro";
      hash = "sha256-DXwvix5nLvluDtKT46Urf/IEvJfuE2pXh/3+V73aVAI=";
    };
    nativeBuildInputs = [ brotli ];
    dontUnpack = true;
    # Prebuilt binaries run inside the FHS environment; leave them untouched.
    dontFixup = true;
    # A brotli-compressed tar with the install tree under `files/`.
    installPhase = ''
      mkdir -p "$out"
      brotli -dc < "$src" | tar -x -C "$out" --strip-components=1 files
    '';
  });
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
buildFHSEnv {
  inherit pname version;

  # Same library set the AppImage build ran with.
  inherit (appimageTools.defaultFhsEnvArgs) multiPkgs;
  # gst-libav supplies avdec_aac; without it Phoenix plays AAC videos muted.
  targetPkgs = pkgs: appimageTools.defaultFhsEnvArgs.targetPkgs pkgs ++ [ pkgs.libva pkgs.gst_all_1.gst-libav ];
  # Inject only inside the FHS environment, not into bubblewrap or the host shell.
  profile = ''
    export LD_PRELOAD="${loader}''${LD_PRELOAD:+:$LD_PRELOAD}"
  '';
  # bwrap can't mount over a symlink: mask the driver files the sonames resolve to.
  extraPreBwrapCmds = lib.optionalString hideNvidiaCodecs ''
    nvidia_masks=()
    for lib in libcuda.so.1 libnvcuvid.so.1 libnvidia-encode.so.1; do
      if target=$(${coreutils}/bin/realpath -e "/run/opengl-driver/lib/$lib" 2>/dev/null); then
        nvidia_masks+=(--ro-bind /dev/null "$target")
      fi
    done
  '';
  extraBwrapArgs = lib.optionals hideNvidiaCodecs [ ''"''${nvidia_masks[@]}"'' ];
  runScript = "${phoenix}/bin/discord-phoenix";

  # Phoenix's distro ships no icon; Discord's own package carries the same logo.
  extraInstallCommands = ''
    mkdir -p "$out/share/pixmaps"
    ${lib.getExe brotli} -dc < ${discord.src} | tar -xO files/discord.png > "$out/share/pixmaps/sunbird.png"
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
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "sunbird";
  };
}
