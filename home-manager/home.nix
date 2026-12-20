{
  inputs,
  outputs,
  lib,
  config,
  pkgs,
  host,
  ...
}:
let
  libreofficeExtensions = pkgs.runCommand "libreoffice-extensions-texmaths-0.52.6" {
    src = pkgs.fetchurl {
      url = "https://downloads.sourceforge.net/project/texmaths/0.52.6/TexMaths-0.52.6.oxt";
      hash = "sha256-xFRVObF8qgQhEKNWv28CYxBhqZDiNLMoZwyy7I7sub4=";
    };
    nativeBuildInputs = [ pkgs.unzip ];
  } ''
    mkdir -p $out/texmaths
    # Keep any extensions shipped with LibreOffice.
    bundled=${pkgs.libreoffice-qt6.unwrapped}/lib/libreoffice/share/extensions
    if [ -d "$bundled" ]; then
      cp -rs "$bundled"/. $out/
    fi
    unzip -q "$src" -d $out/texmaths
    # This blue stays legible on both dark and light toolbar backgrounds.
    substituteInPlace $out/texmaths/icons/{about,eq,numeq,recomp,texmaths,text}.svg \
      --replace-fail '#295e9e' '#5e91cf'
    # Bundled defaults leave the user's mutable profile and other settings intact.
    cp -r ${../assets/libreoffice/appearance} $out/appearance
  '';
  texmathsTex = pkgs.texliveSmall.withPackages (ps: [ ps.dvisvgm ps.dvipng ]);
  quick-record-script = pkgs.writeScriptBin "quick-record" (
    builtins.readFile ../assets/scripts/quick-record.sh
  );
  remove-background = pkgs.writeScriptBin "remove-background" ''
    #!${pkgs.python3.withPackages (ps: [ ps.rembg ])}/bin/python3
    import argparse
    from pathlib import Path

    parser = argparse.ArgumentParser(description="Remove an image background using U2-Net.")
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    from rembg import new_session, remove

    image = args.input.read_bytes()
    result = remove(image, session=new_session("u2net"))
    args.output.write_bytes(result)
  '';
  quick-rmbg = pkgs.writeShellScriptBin "quick-rmbg" ''
    export PATH=${lib.makeBinPath [ remove-background ]}:$PATH
    ${builtins.readFile ../assets/scripts/quick-rmbg.sh}
  '';
  deadlock-pak-filter = pkgs.writers.writePython3Bin "deadlock-pak-filter" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../assets/scripts/deadlock-pak-filter.py);
  deadlock-cpu-tune = pkgs.writeShellScriptBin "deadlock-cpu-tune" ''
    # As a launch wrapper, it runs the game with Steam's PATH.
    DEADLOCK_CPU_TUNE_GAME_PATH=$PATH
    export PATH=${
      lib.makeBinPath [
        pkgs.gawk
        pkgs.coreutils
        pkgs.diffutils
        pkgs.libnotify
        pkgs.procps
        pkgs.vpkedit
        deadlock-pak-filter
      ]
    }:$PATH
    COMPLOCK_DIR=${pkgs.complock-paks}
    ${builtins.readFile ../assets/scripts/deadlock-cpu-tune.sh}
  '';
in
{
  imports = [
    ./hyprland.nix
    ./hypridle.nix
    ./waybar.nix
    ./git.nix
    ./1password.nix
    ./ssh.nix
    ./neovim.nix
    ./xdg.nix
    ./wofi.nix
    ./theme.nix
    ./development.nix
    ./agentic.nix
    ./hwaccel.nix
    ./winapps.nix
    ./mpv.nix

    inputs.opnix.homeManagerModules.default
    inputs.omp.homeManagerModules.default
  ]
  ++ (if host == "supernova" then [ ./overrides/supernova.nix ] else [ ])
  ++ (if builtins.elem host [ "galaxy" "horizon" ] then [ ./overrides/galaxy.nix ] else [ ])
  ++ (if host == "horizon" then [ ./overrides/horizon.nix ] else [ ]);

  nixpkgs = {
    # You can add overlays here
    overlays = [
      # Add overlays your own flake exports (from overlays and pkgs dir):
      outputs.overlays.additions
      outputs.overlays.modifications
      outputs.overlays.dolphinFix
      outputs.overlays.hyprland
      inputs.backplane.overlays.default
    ];
    # Configure your nixpkgs instance
    config = {
      # Disable if you don't want unfree packages
      allowUnfree = true;
      # Workaround for https://github.com/nix-community/home-manager/issues/2942
      allowUnfreePredicate = _: true;
    };
  };

  home = {
    username = "derock";
    homeDirectory = "/home/derock";
  };

  # Add stuff for your user as you see fit:
  home.packages =
    with pkgs;
    [
      # browser (i am indecisive)
      google-chrome
      firefox
      # microsoft-edge
      inputs.zen-browser.packages."${pkgs.stdenv.hostPlatform.system}".default
      backplane # agentic hardware workspace (via inputs.backplane overlay)

      # file browser
      kdePackages.ark # zip
      kdePackages.dolphin
      kdePackages.kio
      kdePackages.kio-fuse
      kdePackages.kio-extras
      kdePackages.qtsvg

      # basic desktop apps
      kdePackages.kate
      kdePackages.gwenview

      # other apps
      mpv
      inputs.ytm-rs.packages."${pkgs.stdenv.hostPlatform.system}".ytm-rs
      obsidian
      inkscape-with-extensions
      darktable # withAi enabled via overlays/default.nix
      interactive-bg-remover # pkgs/interactive-bg-remover.nix
      leela
      handbrake

      # social media
      (discord.override {
        withVencord = true;
      })
      sunbird
      thunderbird # need >145 for Exchange

      # gaymin
      # Plain steam here would shadow the NixOS launcher and its extraCompatPackages.
      mangohud
      wineWow64Packages.staging
      winetricks
      prismlauncher
      gamescope
      #bottles - use flatpak instead flatpak install flathub com.usebottles.bottles
      lutris

      # vpn
      v2raya

      unzip
      yt-dlp
      (pkgs.wrapOBS {
        plugins = with pkgs.obs-studio-plugins; [
          obs-vaapi
        ];
       })

      zoom-us

      # slicer stuff
      prusa-slicer

      # my scripts
      quick-record-script
      quick-rmbg
      deadlock-cpu-tune # re-run after Deadlock updates
      remove-background

      # productivity
      (libreoffice-qt6.override {
        extraMakeWrapperArgs = [
          "--add-flags"
          "-env:BUNDLED_EXTENSIONS=file://${libreofficeExtensions}"
          "--prefix"
          "PATH"
          ":"
          (lib.makeBinPath [ texmathsTex pkgs.which ])
        ];
      })
      hunspell
      hunspellDicts.en_US
      localsend

      rusty-teams

      comma
    ]
    ++ lib.optionals (builtins.elem host [ "supernova" "galaxy" "horizon" ]) [
      seadrive # Virtual drive; accounts and cache settings stay GUI-managed.
    ];

  # Take over the upstream installer's local entries, which shadow profile entries.
  xdg.dataFile."applications/sunbird.desktop" = {
    source = "${pkgs.sunbird}/share/applications/sunbird.desktop";
    force = true;
  };
  xdg.dataFile."applications/sunbird-gate-only.desktop" = {
    source = "${pkgs.sunbird}/share/applications/sunbird-gate-only.desktop";
    force = true;
  };

  # Rusty Teams 0.7.0 drives its sign-in browser by PID and only signals processes
  # whose comm names a browser; Nix-wrapped Firefox/Zen run as `.zen-wrapped`, so it
  # can never stop them. Chrome speaks CDP and runs as `chrome`. This file is the
  # Settings > General > "Teams session browser" choice, now read-only; force
  # replaces a copy the app wrote itself.
  xdg.dataFile."rusty-teams-sign-in-browser" = {
    text = "${pkgs.google-chrome}/bin/google-chrome-stable";
    force = true;
  };

  # darktable AI (withAi) needs an ONNX Runtime lib it can find. darktable
  # ignores LD_LIBRARY_PATH and only globs FHS paths (empty on NixOS) and
  # ~/.local/lib/onnxruntime-*/ recursively for libonnxruntime.so.* — so expose
  # the nixpkgs CPU build here. CPU EP already uses Intel-optimized kernels; the
  # parked NVIDIA dGPU (PRIME offload) isn't worth the battery for occasional
  # per-image inference. For GPU later: override onnxruntime with cudaSupport
  # and set darktable's plugins/ai/ort_library_path to that .so.
  home.file.".local/lib/onnxruntime-${pkgs.onnxruntime.version}/libonnxruntime.so.${pkgs.onnxruntime.version}".source =
    "${pkgs.lib.getLib pkgs.onnxruntime}/lib/libonnxruntime.so.${pkgs.onnxruntime.version}";

  # my cfg stuff
  rockcfg = {
    onepass.enable = true;
    git.enable = true;
  };

  # Enable home-manager and git
  programs.home-manager.enable = true;
  services.kdeconnect.enable = true;

  # Nicely reload system units when changing configs
  systemd.user.startServices = "sd-switch";

  # make fonts work
  fonts.fontconfig.enable = true;

  # https://nixos.wiki/wiki/FAQ/When_do_I_update_stateVersion
  home.stateVersion = "23.05";
}
