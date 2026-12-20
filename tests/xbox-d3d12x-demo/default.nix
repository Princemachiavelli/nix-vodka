{
  lib,
  pkgsCross,
}:

let
  mingw = pkgsCross.mingw-ucrt-x86_64;
in
mingw.stdenv.mkDerivation {
  pname = "vodka-xbox-d3d12x-demo";
  version = "0.1.0";

  src = ./.;

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    ${mingw.stdenv.cc.bintools.targetPrefix}dlltool -d d3d12_xs.def -l libd3d12_xs.a
    $CC -O2 -Wall -Wextra -o xbox_d3d12x_demo.exe xbox_d3d12x_demo.c \
      -L. -ld3d12_xs -luuid
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 xbox_d3d12x_demo.exe "$out/bin/xbox_d3d12x_demo.exe"
    runHook postInstall
  '';

  meta = {
    description = "Synthetic Xbox Series D3D12.X PE title that renders real frames through VODKA's HLE and RDNA2 shader translator";
    license = lib.licenses.mit;
    platforms = [ "x86_64-windows" ];
  };
}
