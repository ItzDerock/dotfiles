# Experimental variant of GE-Proton-Deadlock: BP602's release with the x86_64
# ntdll rebuilt from the release's own sources plus ./patches.
# See hosts/horizon/deadlock.md.
{
  lib,
  stdenv,
  runCommand,
  fetchFromGitHub,
  fetchurl,
  pkgsCross,
  autoconf,
  bison,
  flex,
  gitMinimal,
  patchelf,
  perl,
  python3,
  mkProtonBinDerivation,
  proton-ge-deadlock,
}:
let
  # The sources of BP602's GE-Proton11-19-deadlock release.
  wine = fetchFromGitHub {
    owner = "ValveSoftware";
    repo = "wine";
    rev = "7f082c6bc0fefc57c20b6081f65046a22ee8441e";
    hash = "sha256-pyLIWXA+ADKWNI1B+Li+04J0GVxoyqcbileoudEffUc=";
  };
  wine-staging = fetchFromGitHub {
    owner = "wine-staging";
    repo = "wine-staging";
    rev = "6cc805ea57132eeaf44764e9213823c9b8d0d300";
    hash = "sha256-Yhf0HjfrKxo/AY1jrK+iovwsx3hB/GZiWv2zeBGAels=";
  };
  ge = fetchFromGitHub {
    owner = "GloriousEggroll";
    repo = "proton-ge-custom";
    rev = "GE-Proton11-19";
    hash = "sha256-cnls9A6u9odxgCYPUH1sn9fRVxGi3sapfkYURGmQguk=";
  };
  bp602 = fetchFromGitHub {
    owner = "BP602";
    repo = "proton-ge-deadlock";
    rev = "5e52c3ceaba5d5bb3e5b6f69d49960f5332f6684";
    hash = "sha256-wr2Glg2Xbq4d0fmXZJkRims1Q6t1QgzrmDJ/Val514I=";
  };
  # GE's preparation reverts this commit, which deleted the generated autoconf files.
  wine-restore-autoconf = fetchurl {
    name = "wine-restore-autoconf.patch";
    url = "https://github.com/ValveSoftware/wine/commit/e813ca5771658b00875924ab88d525322e50d39f.patch";
    hash = "sha256-3IY6YCY4VXSWv2PVbB2bu/u0STZlL07MNvbdGVF8ZJ8=";
  };

  ntdll = stdenv.mkDerivation {
    pname = "proton-ge-deadlock-lab-ntdll";
    version = "GE-Proton11-19";

    dontUnpack = true;
    dontConfigure = true;
    # GE builds ntdll without fortify or stack protector.
    hardeningDisable = [ "all" ];

    nativeBuildInputs = [
      autoconf
      bison
      flex
      gitMinimal
      patchelf
      perl
      python3
      pkgsCross.mingw-msvcrt-x86_64.buildPackages.gcc
    ];

    buildPhase = ''
      runHook preBuild

      # GE's Wine preparation (protonprep-valve-staging.sh: its helper functions and
      # Wine section), then BP602's Wine patches, as BP602's release build does.
      cp -r ${wine} wine
      cp -r ${wine-staging} wine-staging
      chmod -R u+w wine wine-staging
      mkdir -p wine/dlls/wineopenxr
      cp -r ${ge}/wineopenxr/. wine/dlls/wineopenxr/
      chmod -R u+w wine/dlls/wineopenxr
      patchShebangs --build wine wine-staging
      ln -s ${ge}/patches patches
      cd wine
      patch -R -p1 < ${wine-restore-autoconf}
      set +u
      source <(sed -n '1,15p;155,1169p' ../patches/protonprep-valve-staging.sh)
      for p in ${bp602}/patches/wine/*.patch ${./patches}/*.patch; do
        patch -Np1 --fuzz=0 < "$p"
      done
      autoreconf -f
      perl tools/make_requests
      XDG_CACHE_HOME=$TMPDIR/cache python3 dlls/winevulkan/make_vulkan -x vk.xml -X video.xml
      perl tools/make_specfiles
      cd ..

      # GE's x86_64 CFLAGS (Makefile.in), without debug info.
      flags="-O2 -fwrapv -fno-strict-aliasing -ffunction-sections -fdata-sections -fno-omit-frame-pointer -mcmodel=small -march=nocona -mtune=core-avx2 -mfpmath=sse"
      mkdir build
      cd build
      ../wine/configure \
        --prefix=/build/dst-wine-x86_64 --libdir=/build/dst-wine-x86_64/lib \
        --enable-win64 --enable-archs=x86_64 --with-mingw=gcc --disable-tests \
        --without-x --without-wayland --without-freetype \
        CFLAGS="$flags" CROSSCFLAGS="$flags"
      make -j$NIX_BUILD_CORES dlls/ntdll/all

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm755 dlls/ntdll/ntdll.so $out/lib/wine/x86_64-unix/ntdll.so
      install -Dm755 dlls/ntdll/x86_64-windows/ntdll.dll $out/lib/wine/x86_64-windows/ntdll.dll
      # Like GE's: the Steam Runtime provides libc and libgcc_s.
      patchelf --remove-rpath $out/lib/wine/x86_64-unix/ntdll.so
      runHook postInstall
    '';

    dontPatchELF = true;
    dontStrip = true;
  };

  # Wine finds wineserver, the other ntdll and its DLL directories from the real
  # paths of the running loader and of ntdll.so (the 32-bit one starts every
  # process). Those files, bin/ and default_pfx/ (whose relative links must
  # reach this tool's ntdll.dll) are copies; everything else links to the release.
  dist = runCommand "proton-ge-deadlock-lab-dist" { } ''
    base=${proton-ge-deadlock.src}
    mkdir -p $out/files/lib/wine $out/files/share
    for f in $base/*; do
      case ''${f##*/} in
        files | version) ;;
        *) ln -s $f $out/ ;;
      esac
    done
    echo "$(cut -d' ' -f1 $base/version) GE-Proton11-19-deadlock-lab" > $out/version
    cp -a $base/files/bin $out/files/bin
    for f in $base/files/lib/*; do
      [ ''${f##*/} = wine ] || ln -s $f $out/files/lib/
    done
    for f in $base/files/lib/wine/*; do
      case ''${f##*/} in
        i386-unix | x86_64-unix | x86_64-windows)
          mkdir $out/files/lib/wine/''${f##*/}
          for g in $f/*; do
            case ''${g##*/} in
              wine | wine64 | wine-preloader | wine64-preloader | ntdll.so) cp -a $g $out/files/lib/wine/''${f##*/}/ ;;
              *) ln -s $g $out/files/lib/wine/''${f##*/}/ ;;
            esac
          done
          ;;
        *) ln -s $f $out/files/lib/wine/ ;;
      esac
    done
    rm $out/files/lib/wine/x86_64-unix/ntdll.so $out/files/lib/wine/x86_64-windows/ntdll.dll
    cp ${ntdll}/lib/wine/x86_64-unix/ntdll.so $out/files/lib/wine/x86_64-unix/
    cp ${ntdll}/lib/wine/x86_64-windows/ntdll.dll $out/files/lib/wine/x86_64-windows/
    for f in $base/files/share/*; do
      [ ''${f##*/} = default_pfx ] || ln -s $f $out/files/share/
    done
    cp -a $base/files/share/default_pfx $out/files/share/
  '';
in
mkProtonBinDerivation {
  pname = "proton-ge-deadlock-lab";
  version = "GE-Proton11-19-deadlock-lab";
  steamDisplayName = "GE-Proton-Deadlock-Lab";

  variants.x86_64-linux = {
    # The name in the release's compatibilitytool.vdf; it becomes steamDisplayName.
    toolName = "GE-Proton11-19-deadlock";
    src = dist;
  };

  passthru = { inherit ntdll; };

  meta = {
    description = "GE-Proton-Deadlock with experimental ntdll synchronization patches";
    homepage = "https://github.com/BP602/proton-ge-deadlock";
    license = with lib.licenses; [
      bsd3
      lgpl21Plus
    ];
  };
}
