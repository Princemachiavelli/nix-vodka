{
  lib,
  rustPlatform,
  rustToolchain,
  pkg-config,
  gtk3,
  webkitgtk_4_1,
  libsoup_3,
  openssl,
  libayatana-appindicator,
  glib-networking,
  librsvg,
  gdk-pixbuf,
  vodkaSrc,
  vodka-launcher-ui,
  vodka-runtime,
  version,
  buildId,
  sourceCommit,
}:

rustPlatform.buildRustPackage {
  pname = "vodka-launcher";
  inherit version;
  src = vodkaSrc;

  patches = [
    ../patches/0001-nixos-path-lookup.patch
    ../patches/0002-shader-pack-sha256-env.patch
    ../patches/0003-allow-aarch64-proton.patch
  ];

  cargoRoot = "launcher/src-tauri";
  buildAndTestSubdir = "launcher/src-tauri";
  cargoLock.lockFile = "${vodkaSrc}/launcher/src-tauri/Cargo.lock";

  rustc = rustToolchain;
  cargo = rustToolchain;

  nativeBuildInputs = [ pkg-config ];

  buildInputs = [
    gtk3
    webkitgtk_4_1
    libsoup_3
    openssl
    libayatana-appindicator
    glib-networking
    librsvg
    gdk-pixbuf
  ];

  env = {
    VODKA_BUILD_ID = buildId;
    VODKA_SOURCE_COMMIT = sourceCommit;
  };

  preBuild = ''
    mkdir -p launcher/dist
    cp -r "${vodka-launcher-ui}/dist/." launcher/dist/
    export VODKA_SHADER_PACK_SHA256="$(tr -d '\r\n' < "${vodka-runtime}/share/vodka/shader-pack.sha256")"
  '';

  preCheck = ''
    export VODKA_SHADER_PACK_SHA256="$(tr -d '\r\n' < "${vodka-runtime}/share/vodka/shader-pack.sha256")"
  '';

  # Upstream v0.8.1 bug: these two tests construct `Config::default()` instead of
  # `Config::initial(base)` and compare against `Config::load(base)`, which on
  # Linux populates `cache_dir` / `automatic` from `$HOME`.
  checkFlags = [
    "--skip=profiles::tests::names_are_trimmed_unique_and_default_is_protected"
    "--skip=profiles::tests::round_trips_custom_profiles_without_overwriting_existing_profiles"
  ];

  postInstall = ''
    mkdir -p "$out/libexec/vodka"
    mv "$out/bin/larp-launcher" "$out/libexec/vodka/vodka-launcher"
    rmdir "$out/bin" 2>/dev/null || true
  '';

  meta = {
    description = "Native Linux Tauri desktop launcher for VODKA";
    homepage = "https://github.com/skuza-oss/vodka";
    license = lib.licenses.gpl3Plus;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
