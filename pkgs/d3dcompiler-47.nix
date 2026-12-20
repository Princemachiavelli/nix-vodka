{
  lib,
  stdenvNoCC,
  fetchurl,
  cabextract,
}:

let
  # Microsoft Windows SDK x64 D3DCompiler_47 (pinned in upstream linux/setup.sh).
  sdkCab = fetchurl {
    url = "https://download.microsoft.com/download/38ab8f6d-3676-4860-ae84-3361308b9d7f/KIT_BUNDLE_WINDOWSSDK_MEDIACREATION/Installers/61d57a7a82309cd161a854a6f4619e52.cab";
    sha256 = "d951f1eefc051643ed28a0ba8bee804097bb9d6e7ee309d5c1be04f8272c0486";
  };
  cabMember = "fil3585cb2ea5db13cc0838f8d06b5c9679";
  expectedDllSha256 = "3e56c1a0867aa04cbca948b3664fcac5d51275865cd044a45a3fd6ce636ee914";
in
stdenvNoCC.mkDerivation {
  pname = "vodka-d3dcompiler-47";
  version = "10.0.26100";

  dontUnpack = true;
  nativeBuildInputs = [ cabextract ];

  installPhase = ''
    runHook preInstall
    cabextract -q -L -F "${cabMember}" -d "$TMPDIR" "${sdkCab}"
    actual=$(sha256sum "$TMPDIR/${cabMember}" | cut -d' ' -f1)
    if [[ "$actual" != "${expectedDllSha256}" ]]; then
      echo "d3dcompiler_47.dll SHA-256 mismatch: expected ${expectedDllSha256}, got $actual" >&2
      exit 1
    fi
    install -Dm644 "$TMPDIR/${cabMember}" "$out/share/vodka/d3dcompiler_47.dll"
    runHook postInstall
  '';

  meta = {
    description = "Verified Microsoft Windows SDK x64 d3dcompiler_47.dll required by VODKA on Linux";
    homepage = "https://developer.microsoft.com/en-us/windows/downloads/windows-sdk/";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
