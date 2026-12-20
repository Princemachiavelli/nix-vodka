{
  lib,
  stdenvNoCC,
  vodkaSrc,
  vodka-runtime,
  vodka-launcher,
  version,
}:

stdenvNoCC.mkDerivation {
  pname = "vodka-portable";
  inherit version;
  src = vodkaSrc;

  patches = [
    ../patches/0003-allow-aarch64-proton.patch
  ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"/{linux,scripts,licenses,shader-replace}

    install -m755 "${vodka-runtime}/bin/vodka.exe" "$out/vodka.exe"
    install -m755 "${vodka-launcher}/libexec/vodka/vodka-launcher" "$out/vodka-launcher"
    cp -r "${vodka-runtime}/share/vodka/shader-replace/." "$out/shader-replace/"

    for script in common.sh run.sh setup.sh; do
      tr -d '\r' < "linux/$script" > "$out/linux/$script"
      chmod 755 "$out/linux/$script"
    done
    install -m644 linux/README.md "$out/linux/"
    install -m644 scripts/get-runtimes.ps1 "$out/scripts/"

    install -m644 crates/larp-overlay/assets/OFL.txt "$out/licenses/Archivo-OFL.txt"
    install -m644 crates/larp-gpu/d3d12ma/LICENSE.txt "$out/licenses/D3D12MA-LICENSE.txt"
    install -m644 crates/larp-gpu/d3d12ma/NOTICES.txt "$out/licenses/D3D12MA-NOTICES.txt"
    install -m644 crates/larp-gpu/src/nis/LICENSE.txt "$out/licenses/NIS-LICENSE.txt"
    install -m644 crates/larp-ultrawide/CREDITS.txt "$out/licenses/VI-Ultrawide-CREDITS.txt"
    install -m644 LICENSE README.md CHANGELOG.md "$out/"

    runHook postInstall
  '';

  meta = {
    description = "VODKA portable Linux layout: Windows runtime, compiled shaders and native launcher";
    homepage = "https://github.com/skuza-oss/vodka";
    changelog = "https://github.com/skuza-oss/vodka/blob/main/CHANGELOG.md";
    license = lib.licenses.gpl3Plus;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
