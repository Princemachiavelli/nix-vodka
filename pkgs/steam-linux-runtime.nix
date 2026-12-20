{
  lib,
  stdenvNoCC,
  fetchurl,
  xz,
}:

let
  # GE-Proton 11-17 requires Steam Linux Runtime 4:
  # - x86_64-linux:  steamrt4       (appid 4183110)
  # - aarch64-linux: steamrt4-arm64 (appid 4185400)
  version = "4.0.20261209.273066";

  variants = {
    "x86_64-linux" = {
      variant = "steamrt4";
      archive = "SteamLinuxRuntime_4.tar.xz";
      sha256 = "137c4bbb3527de425518e404b9b188c88f07886fecc29504134f29e7f28ee0ef";
    };
    "aarch64-linux" = {
      variant = "steamrt4-arm64";
      archive = "SteamLinuxRuntime_4-arm64.tar.xz";
      sha256 = "2382203671c227d563dbae48d3bc5efc7bdc9c2ccc3a062ca9ee90a335d0de64";
    };
  };

  selected =
    variants.${stdenvNoCC.hostPlatform.system}
      or (throw "Unsupported system for steam-linux-runtime: ${stdenvNoCC.hostPlatform.system}");

  src = fetchurl {
    url = "https://repo.steampowered.com/steamrt4/images/${version}/${selected.archive}";
    inherit (selected) sha256;
  };
in
stdenvNoCC.mkDerivation {
  pname = "vodka-steam-linux-runtime-${selected.variant}";
  inherit version src;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  # Never rewrite ELF headers, shebangs, or mtree-checked files inside pressure-vessel.
  dontFixup = true;

  nativeBuildInputs = [ xz ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/umu/${selected.variant}"
    tar -xJf "$src" --strip-components=1 -C "$out/umu/${selected.variant}"

    # Match the post-install artifacts umu-launcher creates and checks.
    ln -s _v2-entry-point "$out/umu/${selected.variant}/umu"
    printf 'ok\n' > "$out/umu/${selected.variant}/.installed.ok"

    cat > "$out/umu/umu-shim" <<'EOF'
    #!/bin/sh

    if [ "''${XDG_CURRENT_DESKTOP}" = "gamescope" ] || [ "''${XDG_SESSION_DESKTOP}" = "gamescope" ]; then
        # Check if STEAM_MULTIPLE_XWAYLANDS is set to 1
        if [ "''${STEAM_MULTIPLE_XWAYLANDS}" = "1" ]; then
            # Check if DISPLAY is set, if not, set it to ":1"
            if [ -z "''${DISPLAY}" ]; then
                export DISPLAY=":1"
            fi
        fi
    fi

    # Execute the passed command
    exec "$@"
    EOF
    chmod 0755 "$out/umu/umu-shim"

    runHook postInstall
  '';

  passthru = {
    inherit (selected) variant;
  };

  meta = {
    description = "Pre-packaged Steam Linux Runtime 4 (${selected.variant}) for zero-download umu-launcher execution";
    homepage = "https://repo.steampowered.com/steamrt4/";
    license = with lib.licenses; [
      mit
      bsd3
      gpl2Plus
      lgpl21Plus
    ];
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
