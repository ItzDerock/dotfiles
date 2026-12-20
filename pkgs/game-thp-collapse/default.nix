{ writers }:
writers.writePython3Bin "game-thp-collapse" { flakeIgnore = [ "E501" ]; } (builtins.readFile ./game-thp-collapse.py)
