# Two paks from CompLock (https://deadlockconfig.com, HoppCX and jcStani):
# Particle Pruning with stock tracers and hit effects, and the sound stack
# update cap. deadlock-cpu-tune --complock mounts them without the files the
# installed game has changed since.
#
# To update, take each pak's new token from the site's pack data
# (`files.<pak>.parts[0].url`, also in baxter-society/complock's
# data/options.json), then update the tokens, hashes, `release` and the date.
{
  fetchurl,
  python3,
  runCommand,
}:
let
  # baxter-society/complock mirrors the same files as immutable release assets.
  release = "packs-b6860-6b65ca4f";
  pak = name: token: hash: {
    inherit token;
    src = fetchurl {
      urls = [
        "https://deadlockconfig.com/dl/pack/${name}.${token}.z"
        "https://github.com/baxter-society/complock/releases/download/${release}/${name}.${token}.z"
      ];
      inherit hash;
    };
  };
  particles = pak "particlepruning_stocktracers" "fd2a06beb7" "sha256-DbW75ew3IpMB7IRhbwoLFW9zLyx0YSlB8PnMyi/Rujs=";
  sound = pak "soundcap" "af99a150bd" "sha256-4mlYaIhf2wOguXvnu1UNv12I7cbIK2JyNWK4+pEPiJE=";
in
runCommand "complock-paks-2026-11-23" { nativeBuildInputs = [ python3 ]; } ''
  mkdir $out
  python3 ${./unpack.py} $out \
    particles ${particles.src} ${particles.token} \
    sound ${sound.src} ${sound.token}
''
