{
  lib,
  stdenv,
  runCommand,
  fetchPnpmDeps,
  nodejs_24,
  pnpm_11,
  pnpmConfigHook,
  vodkaSrc,
  version,
  pnpmDepsHash ? "sha256-KcgPiKa7k+b74VQs6NLkgkR9wS7WQK8rNkIR+5JYEoo=",
}:

let
  patchedSrc = runCommand "vodka-launcher-ui-src-${version}" { } ''
    cp -r "${vodkaSrc}" "$out"
    chmod -R u+w "$out"
    substituteInPlace "$out/launcher/pnpm-workspace.yaml" \
      --replace-fail 'storeDir: .pnpm-store' ""
  '';
in
stdenv.mkDerivation {
  pname = "vodka-launcher-ui";
  inherit version;
  src = patchedSrc;

  pnpmRoot = "launcher";
  pnpmDeps = fetchPnpmDeps {
    pname = "vodka-launcher-ui";
    inherit version;
    src = "${patchedSrc}/launcher";
    pnpm = pnpm_11;
    fetcherVersion = 5;
    hash = pnpmDepsHash;
  };

  nativeBuildInputs = [
    nodejs_24
    pnpm_11
    pnpmConfigHook
  ];

  doCheck = true;

  buildPhase = ''
    runHook preBuild
    pnpm --dir launcher build
    runHook postBuild
  '';

  checkPhase = ''
    runHook preCheck
    pnpm --dir launcher test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -r launcher/dist "$out/dist"
    runHook postInstall
  '';

  meta = {
    description = "Shared frontend UI assets for the VODKA desktop launcher";
    homepage = "https://github.com/skuza-oss/vodka";
    license = lib.licenses.gpl3Plus;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
