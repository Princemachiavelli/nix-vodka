{
  stdenvNoCC,
  python3,
}:

stdenvNoCC.mkDerivation {
  pname = "vodka-xbox-shader-fixtures";
  version = "0.1.0";

  dontUnpack = true;
  nativeBuildInputs = [ python3 ];

  buildPhase = ''
    runHook preBuild
    python3 ${./gen_xbox_shaders.py} ./shaders
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/vodka-xbox-shaders"
    cp -r ./shaders/* "$out/share/vodka-xbox-shaders/"
    runHook postInstall
  '';
}
