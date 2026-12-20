# Custom packages, that can be defined similarly to ones from nixpkgs
# You can build them using 'nix build .#example'
pkgs:
let
  proton-ge-deadlock = pkgs.callPackage ./proton-ge-deadlock.nix { };
in
{
  interactive-bg-remover = pkgs.callPackage ./interactive-bg-remover.nix { };
  seadrive = pkgs.callPackage ./seadrive.nix { };
  sunbird = pkgs.callPackage ./sunbird.nix { };
  rusty-teams = pkgs.callPackage ./rusty-teams.nix { };
  kickoff-dot-desktop = pkgs.callPackage ./kickoff-dot-desktop.nix { };
  probe-rs-rules = pkgs.callPackage ./probe-rs-rules.nix { inherit pkgs; };
  # Pinned CompLock particle and sound paks for deadlock-cpu-tune --complock.
  complock-paks = pkgs.callPackage ./complock-paks { };
  inherit proton-ge-deadlock;
  # Experimental: same release with extra ntdll patches, a separate Steam tool.
  proton-ge-deadlock-lab = pkgs.callPackage ./proton-ge-deadlock-lab { inherit proton-ge-deadlock; };
}
