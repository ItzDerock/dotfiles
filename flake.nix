{
  description = "Your new nix config";

  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org"
      "https://hyprland.cachix.org"
      # Make the pinned kernel cache available before the new system is activated.
      "https://cache.lantian.pub/lantian"
      # "https://cuda-maintainers.cachix.org"
      "https://devenv.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc="
      "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
      # "cuda-maintainers.cachix.org-1:0dq3bujKpuEPMCX6U4WylrUDZ9JyUG0VpVZa7CNfq5E="
    ];

    trustedUsers = [
      "root"
      "@wheel"
      "derock"
    ];
  };

  inputs = {
    self.submodules = true;

    # Nixpkgs
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    # Fast channel for packages that go stale in nixos-unstable (t3code).
    # Bump with 'nix flake update nixpkgs-small'.
    nixpkgs-small.url = "github:nixos/nixpkgs/nixos-unstable-small";

    # Home manager
    home-manager = {
      # unstable
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # - HYPRLAND STUFF
    hyprland = {
      url = "github:hyprwm/Hyprland/v0.57.2";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hyprpicker.url = "github:hyprwm/hyprpicker";

    hyprsplit = {
      url = "github:shezdy/hyprsplit";
      # Only the Lua module is used; do not import another Hyprland dependency graph.
      flake = false;
    };

    hyprqt6engine = {
      url = "github:hyprwm/hyprqt6engine";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hyprexpo = {
      # Stable plugin release pinned upstream to the same Hyprland v0.57.2.
      url = "github:sandwichfarm/hyprexpo/v0.57.2+1";
      inputs.hyprland.follows = "hyprland";
    };

    hyprcapture = {
      url = "github:gfhdhytghd/HyprCapture";
      inputs.hyprland.follows = "hyprland";
    };

    # Shell
    caelestia = {
      # url = "github:caelestia-dots/shell";
      url = "path:./external/caelestia-shell";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # cursor theme
    rose-pine-hyprcursor.url = "github:ndom91/rose-pine-hyprcursor";

    # nixvim
    nixvim = {
      url = "github:nix-community/nixvim";
      # input.nixpkgs.follows = "nixpkgs";
    };

    nix4nvchad = {
      url = "github:nix-community/nix4nvchad";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    stylix.url = "github:danth/stylix";

    # Secrets w/ 1password
    opnix = {
      url = "github:brizzbuzz/opnix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Browser
    zen-browser = {
      url = "github:youwen5/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    omp = {
      url = "github:can1357/oh-my-pi";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    backplane = {
      url = "github:ItzDerock/backplane-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Face authentication (IR camera) for sudo/polkit on horizon
    gaze = {
      url = "github:GunduLabs/gaze";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # kernel
    cachyos-kernel.url = "github:xddxdd/nix-cachyos-kernel/release";

    wshowkeys = {
      url = "github:DreamMaoMao/wshowkeys";
      inputs.nixpkgs.follows = "nixpkgs"; # optional
    };

    ytm-rs = {
      url = "github:grapedjuice/ytm-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      ...
    }@inputs:
    let
      inherit (self) outputs;
      # Supported systems for your flake packages, shell, etc.
      systems = [
        "aarch64-linux"
        "i686-linux"
        "x86_64-linux"
        "aarch64-darwin"
        "x86_64-darwin"
      ];
      # This is a function that generates an attribute by calling a function you
      # pass to it, with each system as an argument
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      # Your custom packages
      # Accessible through 'nix build', 'nix shell', etc
      packages = forAllSystems (system: import ./pkgs nixpkgs.legacyPackages.${system});
      # Formatter for your nix files, available through 'nix fmt'
      # Other options beside 'alejandra' include 'nixpkgs-fmt'
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.alejandra);

      # Your custom packages and modifications, exported as overlays
      overlays = import ./overlays { inherit inputs; };
      # Reusable nixos modules you might want to export
      # These are usually stuff you would upstream into nixpkgs
      nixosModules = import ./modules/nixos;
      # Reusable home-manager modules you might want to export
      # These are usually stuff you would upstream into home-manager
      homeManagerModules = import ./modules/home-manager;

      # NixOS configuration entrypoint
      # Available through 'nixos-rebuild --flake .#your-hostname'
      nixosConfigurations = {
        galaxy = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs outputs; };
          modules = [
            ./hosts/galaxy/configuration.nix
            inputs.stylix.nixosModules.stylix
            inputs.opnix.nixosModules.default
            inputs.lanzaboote.nixosModules.lanzaboote
          ];
        };

        horizon = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs outputs; };
          modules = [
            ./hosts/horizon/configuration.nix
            inputs.stylix.nixosModules.stylix
            inputs.opnix.nixosModules.default
            inputs.lanzaboote.nixosModules.lanzaboote
          ];
        };

        supernova = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs outputs; };
          modules = [
            ./hosts/supernova/configuration.nix
            inputs.stylix.nixosModules.stylix
            inputs.opnix.nixosModules.default
            inputs.lanzaboote.nixosModules.lanzaboote
          ];
        };

        nebula = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit inputs outputs; };
          modules = [
            ./hosts/nebula/configuration.nix
            "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
            inputs.stylix.nixosModules.stylix
          ];
        };
      };
    };
}
