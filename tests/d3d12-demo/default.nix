{
  lib,
  pkgsCross,
}:

let
  mingw = pkgsCross.mingw-ucrt-x86_64;
in
mingw.stdenv.mkDerivation {
  pname = "vodka-d3d12-demo";
  version = "0.1.0";

  src = ./.;

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -Wextra -o d3d12_demo.exe d3d12_demo.c -ld3d12 -ldxgi -lgdi32 -luser32 -luuid
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 d3d12_demo.exe "$out/bin/d3d12_demo.exe"
    runHook postInstall
  '';

  meta = {
    description = "Minimal Win64 Direct3D 12 swapchain demo for verifying vkd3d-proton + DXVK + Vulkan frames in NixOS VM tests";
    license = lib.licenses.mit;
    platforms = [ "x86_64-windows" ];
  };
}
