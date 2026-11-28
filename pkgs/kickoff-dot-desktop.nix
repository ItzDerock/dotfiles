{ lib
, fetchFromGitHub
, rustPlatform
, fontconfig
, pkg-config
, wayland
, libxkbcommon
, makeWrapper
}:
rustPlatform.buildRustPackage rec {
  pname = "kickoff-dot-desktop";
  version = "0.0.1";

  src = fetchFromGitHub {
    owner = "j0ru";
    repo = pname;
    rev = "87103ff44b0e145bee87cdb591c8fefcf8ef2b52";
    hash = "sha256-1aOk00o1V9UEByuRkqT+YKX5agFFK+hRF126p3kyeS4=";
  };

  cargoHash = "sha256-B5uOzFbvRC1fgtXmrPyzOt6K6leTm30C4tcKTdXFatg=";

  libPath = lib.makeLibraryPath [
    wayland
    libxkbcommon
  ];

  buildInputs = [ fontconfig libxkbcommon ];
  nativeBuildInputs = [ makeWrapper pkg-config ];

  postInstall = ''
    wrapProgram "$out/bin/kickoff-dot-desktop" --prefix LD_LIBRARY_PATH : "${libPath}"
  '';

  meta = with lib; {
    description = "Smol program to read in relevant desktop files and print them in a kickoff compatible format";
    homepage = "https://github.com/j0ru/kickoff-dot-desktop";
    license = licenses.gpl3Plus;
    maintainers = with maintainers; [ derock ];
    platforms = platforms.linux;
  };
}
