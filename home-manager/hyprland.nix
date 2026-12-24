{
  lib,
  inputs,
  pkgs,
  config,
  outputs,
  osConfig,
  ...
}:
let
  cursorTheme = inputs.rose-pine-hyprcursor.packages.${pkgs.stdenv.hostPlatform.system}.default;
  hyprlandPackage = osConfig.programs.hyprland.package;

  # caelestia is a relative `path:` input (see flake.nix), which has no git
  # identity of its own -- so the `rev = self.rev or self.dirtyRev` in its
  # flake.nix falls through to THIS repo's rev. That bakes our commit into
  # -DGIT_REVISION for all four caelestia derivations, forcing a full C++/QML
  # rebuild on every dotfiles commit and every clean->dirty flip.
  #
  # Substitute a rev derived from caelestia's own tree instead: same store path
  # the package already uses for `src`, so it changes when (and only when)
  # caelestia's sources change. GIT_REVISION is cosmetic -- extras/version.cpp
  # prints it for `--version` and nothing else reads it.
  #
  # Keeping the `path:` input (rather than a git ref) is deliberate: it means
  # edits under external/caelestia-shell are picked up on the next rebuild with
  # no commit, push, or `nix flake update`.
  caelestiaSrc = lib.cleanSourceWith {
    name = "caelestia-shell";
    src = inputs.caelestia.outPath;
    # Local CMake outputs must not enter the sandbox or change the source identity.
    # Normalize /./ in relative path inputs before comparing filesystem paths.
    filter = path: _type:
      path != toString (/. + builtins.unsafeDiscardStringContext "${inputs.caelestia.outPath}/build");
  };
  caelestiaRev = builtins.substring 0 32 (builtins.baseNameOf (toString caelestiaSrc));

  # Quickshell connects to Hyprland's event socket once and never again. Hyprland
  # drops event clients that fall ~340 events behind, after which every
  # Hyprland.* binding (bar workspaces, window title) freezes until restart.
  # Its default.nix builds from `nix-gitignore.gitignoreSource ./.`, so patching
  # the source there reaches the unwrapped C++ build and keeps withModules.
  quickshell = inputs.caelestia.inputs.quickshell.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
    withX11 = false;
    withI3 = false;
    nix-gitignore = pkgs.nix-gitignore // {
      gitignoreSource = patterns: src: pkgs.applyPatches {
        name = "quickshell-source";
        src = pkgs.nix-gitignore.gitignoreSource patterns src;
        patches = [ ../patches/quickshell-hyprland-ipc-reconnect.patch ];
      };
    };
  };

  caelestia = (inputs.caelestia.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
    rev = caelestiaRev;
    inherit quickshell;
  }).overrideAttrs (_: {
    src = caelestiaSrc;
  });
  caelestia-cli = inputs.caelestia.inputs.caelestia-cli.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (old: {
    # Structured attributes do not automatically export the VCS version fallback.
    preBuild = (old.preBuild or "") + "\nexport SETUPTOOLS_SCM_PRETEND_VERSION\n";
  });
  # QtMultimedia's FFmpeg backend opens a context for every hw device type the
  # first time it loads. The VDPAU probe calls XOpenDisplay: when Xwayland is
  # gone but Hyprland still holds the :0 socket, that connect() never returns,
  # the shell deadlocks and the bar/background never draw. On PRIME-offload
  # laptops the default probes also wake the dGPU. VAAPI goes through the DRM
  # render node and needs neither; CUDA only where NVIDIA drives the display.
  qtFfmpegHwTypes = if osConfig.rockcfg.nvidia.enable && osConfig.rockcfg.nvidia.primary then "cuda" else "vaapi";
  hyprcapture = inputs.hyprcapture.packages.${pkgs.stdenv.hostPlatform.system}.hyprcapture.override {
    hyprland = hyprlandPackage;
    hyprlandPlugins = pkgs.hyprlandPlugins.override {
      hyprland = hyprlandPackage;
    };
  };
  screen-ocr-recognize = pkgs.writers.writePython3Bin "screen-ocr-recognize" {
    libraries = [ pkgs.python3Packages.rapidocr ];
  } (builtins.readFile ../assets/scripts/screen-ocr.py);
  screen-ocr = pkgs.writeShellApplication {
    name = "screen-ocr";
    runtimeInputs = [
      pkgs.coreutils
      hyprcapture
      pkgs.libnotify
      screen-ocr-recognize
      pkgs.wl-clipboard
    ];
    text = builtins.readFile ../assets/scripts/screen-ocr.sh;
  };
  hyprlandReload = ''
    for instance in /run/user/$(id -u)/hypr/*/; do
      [ -S "$instance/.socket.sock" ] || continue
      HYPRLAND_INSTANCE_SIGNATURE=$(basename "$instance") \
        ${hyprlandPackage}/bin/hyprctl reload || true
    done
  '';
in
{
  # programs.bash.profileExtra = ''
  #   [ "$(tty)" = "/dev/tty1" ] && ! pgrep Hyprland >/dev/null && exec Hyprland &> /dev/null
  # '';

  systemd.user.sessionVariables = config.home.sessionVariables;

  home.packages = with pkgs; [
    # shell
    caelestia-cli
    caelestia

    awww
    foot
    hyprcapture
    screen-ocr
    playerctl

    adwaita-icon-theme
    libnotify

    # theme
    hyprcursor # cursor cursorTheme
    rose-pine-cursor

    inputs.hyprpicker.packages.${pkgs.stdenv.hostPlatform.system}.hyprpicker # color picker + freeze screen
    annotator # editor
    kooha # video recorder

    # launcher
    kickoff
    outputs.packages.${pkgs.stdenv.hostPlatform.system}.kickoff-dot-desktop

    # display window
    nwg-displays
  ];

  services.network-manager-applet.enable = true;

  services.copyq = {
    enable = true;
    forceXWayland = false;
  };

  home.sessionVariables = {
    GDK_SCALE = "1";
    QT_SCALE_FACTOR = "1";
    QT_SCREEN_SCALE_FACTORS = "1;1";
    BROWSER = "zen";
    SUDO_EDITOR = "${pkgs.neovim}/bin/nvim";
    EDITOR = "${pkgs.neovim}/bin/nvim";
    WLR_NO_HARDWARE_CURSORS = "1";

    # enable wayland for stuff
    NIXOS_OZONE_WL = "1";
    QT_QPA_PLATFORM = "wayland;xcb";
    GDK_BACKEND = "wayland";
    SDL_VIDEODRIVER = "wayland";
    CLUTTER_BACKEND = "wayland";

    # Disable QT window decoration
    QT_WAYLAND_DISABLE_WINDOWDECORATION = "1";

    # cursor
    HYPRCURSOR_THEME = "rose-pine-hyprcursor";
    HYPRCURSOR_SIZE = "18";
    XCURSOR_SIZE = "18";
    XCURSOR_THEME = "rose-pine-cursor";
  };

  programs.waybar = {
    enable = true;
  };

  # cursor
  home.file.".local/share/icons/rose-pine-hyprcursor".source =
    "${cursorTheme}/share/icons/rose-pine-hyprcursor/";

  wayland.windowManager.hyprland = {
    enable = true;
    configType = "lua";

    # use Hyprland package from the NixOS module (nixos/wm_hyprland.nix)
    package = null;
    portalPackage = null;

    # make dbus activation inherit all variables
    systemd.variables = [ "--all" ];

    plugins = [
      hyprcapture
      # WIN + TAB, show all workspaces
      ((inputs.hyprexpo.packages.${pkgs.stdenv.hostPlatform.system}.hyprexpo.override {
        # Use the exact compositor and plugin toolchain selected by the host overlay.
        hyprland = hyprlandPackage;
        hyprlandPlugins = pkgs.hyprlandPlugins.override {
          hyprland = hyprlandPackage;
        };
      }).overrideAttrs (_: {
        doCheck = true;
      }))
    ];

    settings = { };

    extraConfig = ''
      require("hyprland-user")
    '' + lib.optionalString osConfig.wm.hyprland.debug.enable ''
      -- Apply after the user config, which normally disables logging.
      hl.config({
        debug = {
          disable_logs = false,
          disable_time = false,
          enable_stdout_logs = true,
        },
      })
    '';
  };

  # HM only auto-reloads Hyprland when its own generated config changes, so
  # reload manually whenever these deployed files change. Discovers the
  # instance via the runtime dir since activation may run without session env
  # (e.g. nixos-rebuild).
  home.file.".config/hypr/hyprland-user.lua" = {
    source = ../assets/hyprland.lua;
    onChange = hyprlandReload;
  };

  home.file.".config/hypr/clamshell.lua" = {
    source = ../assets/clamshell.lua;
    onChange = hyprlandReload;
  };

  home.file.".config/hypr/hyprsplit/init.lua".source = "${inputs.hyprsplit}/init.lua";

  home.activation.createMonitorsLua = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ ! -f "$HOME/.config/hypr/monitors.lua" ]; then
      run mkdir -p "$HOME/.config/hypr"
      run touch "$HOME/.config/hypr/monitors.lua"
    fi
  '';

  # caelestia shell systemd unit
  systemd.user.services.caelestia = {
    Unit = {
      Description = "Caelestia Shell Hyprland";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };

    Service = {
      ExecStart = "${caelestia}/bin/caelestia-shell";
      Environment = [
        "QT_FFMPEG_DECODING_HW_DEVICE_TYPES=${qtFfmpegHwTypes}"
        "QT_FFMPEG_ENCODING_HW_DEVICE_TYPES=${qtFfmpegHwTypes}"
      ];
      Restart = "on-failure";
    };

    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };
}
