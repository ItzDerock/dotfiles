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
  version = "2026.12.17.1810-f215d3acb";
  # Upstream publishes this binary at a rolling URL; update its hash and version together.
  loader = fetchurl {
    url = "https://assets.sunbird.tools/plugins/libphoenix-linux-x86_64.so";
    hash = "sha256-+522ZpQjygPczH8j9DfSxpjMy0Q9ZmVwrRpW7wSUhlg=";
  };
  # The build Sunbird supports: `distros.linux-x86_64` in https://assets.sunbird.tools/discord.json.
  phoenix = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "discord-phoenix";
    version = "2.0.101321";
    src = fetchurl {
      url = "https://stable.dl2.discordapp.net/distro/phoenix/stable/linux/x64/${finalAttrs.version}/full.distro";
      hash = "sha256-UMvHljG9H0JvAbd1MzwMLVeapOVlwifYu7X+OMYShXc=";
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
  # Phoenix plays chat videos through the system GStreamer (playbin):
  # gst-plugins-good supplies qtdemux (MP4/MOV), gst-plugins-bad the VA-API
  # decoders (vah264dec, ...), gst-libav avdec_aac and the software fallbacks.
  # Without them videos fall back to Phoenix's own decoders, which fail here.
  targetPkgs =
    pkgs:
    appimageTools.defaultFhsEnvArgs.targetPkgs pkgs
    ++ (with pkgs; [
      libva
      gst_all_1.gst-plugins-good
      gst_all_1.gst-plugins-bad
      gst_all_1.gst-libav
    ]);
  # Inject only inside the FHS environment, not into bubblewrap or the host shell.
  # noccs: on Xe2+ iGPUs (Lunar/Panther Lake) Mesa allocates Phoenix's Go Live NV12
  # surfaces compressed, but Phoenix shares them as plain linear DMA-BUFs; the
  # self-preview and the VA-API encoder then read compressed bytes (green strips).
  # Only affects Intel's Mesa drivers.
  profile = ''
    export LD_PRELOAD="${loader}''${LD_PRELOAD:+:$LD_PRELOAD}"
    export INTEL_DEBUG="noccs''${INTEL_DEBUG:+,$INTEL_DEBUG}"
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
