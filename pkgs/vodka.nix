{
  lib,
  stdenvNoCC,
  writeShellApplication,
  makeDesktopItem,
  wrapGAppsHook3,
  bash,
  coreutils,
  gnugrep,
  gnused,
  curl,
  cabextract,
  xdg-utils,
  vulkan-tools,
  gtk3,
  webkitgtk_4_1,
  libsoup_3,
  libayatana-appindicator,
  glib-networking,
  librsvg,
  gdk-pixbuf,
  gsettings-desktop-schemas,
  umu-launcher,
  protonPackage,
  steamLinuxRuntime ? null,
  winePackage ? null,
  vodka-wine-setup ? null,
  vodka-portable,
  vodkaSrc,
  version,
  enableProton ? true,
  enableWine ? true,
  withCompilerDll ? false,
  d3dcompiler47 ? null,
}:

let
  syncHelper = import ./sync-install.nix {
    inherit
      lib
      vodka-portable
      withCompilerDll
      d3dcompiler47
      ;
  };

  umuRuntimeHelper = lib.optionalString (enableProton && steamLinuxRuntime != null) (
    import ./prepare-umu-runtime.nix {
      inherit steamLinuxRuntime;
    }
  );

  runtimeTools = [
    bash
    coreutils
    gnugrep
    gnused
    curl
    cabextract
    xdg-utils
    vulkan-tools
  ]
  ++ lib.optionals enableProton [
    umu-launcher
  ]
  ++ lib.optionals (enableWine && winePackage != null) [
    winePackage
  ]
  ++ lib.optionals (enableWine && vodka-wine-setup != null) [
    vodka-wine-setup
  ];

  wrapper = writeShellApplication {
    name = "vodka";
    runtimeInputs = [ coreutils ];
    text = ''
      ${syncHelper}
      ${umuRuntimeHelper}
      sync_vodka_install
    ''
    + lib.optionalString enableProton ''
      if [[ -z "''${PROTONPATH:-}" ]]; then
        export PROTONPATH="${protonPackage.steamcompattool}"
      fi
    ''
    + lib.optionalString (enableProton && steamLinuxRuntime != null) ''
      if [[ -z "''${UMU_FOLDERS_PATH:-}" ]]; then
        prepare_vodka_umu_runtime
      else
        export UMU_RUNTIME_UPDATE="''${UMU_RUNTIME_UPDATE:-0}"
      fi
    ''
    + ''
      exec "$VODKA_INSTALL_ROOT/vodka-launcher" "$@"
    '';
  };

  desktopItem = makeDesktopItem {
    name = "vodka";
    desktopName = "VODKA";
    genericName = "Xbox Series D3D12 Compatibility Layer";
    comment = "High-performance Xbox Series D3D12 compatibility layer and desktop launcher";
    exec = "vodka %U";
    icon = "vodka";
    categories = [ "Game" ];
    terminal = false;
    startupWMClass = "larp-launcher";
  };
in
stdenvNoCC.mkDerivation {
  pname = "vodka";
  inherit version;
  dontUnpack = true;

  nativeBuildInputs = [ wrapGAppsHook3 ];

  buildInputs = [
    gtk3
    webkitgtk_4_1
    libsoup_3
    libayatana-appindicator
    glib-networking
    librsvg
    gdk-pixbuf
    gsettings-desktop-schemas
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 "${wrapper}/bin/vodka" "$out/bin/vodka"
    install -Dm644 "${desktopItem}/share/applications/vodka.desktop" "$out/share/applications/vodka.desktop"
    install -Dm644 "${vodkaSrc}/launcher/src-tauri/icons/icon.png" "$out/share/icons/hicolor/256x256/apps/vodka.png"
    runHook postInstall
  '';

  preFixup = ''
    gappsWrapperArgs+=(--prefix PATH : "${lib.makeBinPath runtimeTools}")
  '';

  meta = {
    description = "VODKA — Windows D3D12 Xbox Series compatibility layer and desktop launcher";
    longDescription = ''
      VODKA runs supported Xbox Series titles on Linux through Proton (via
      umu-launcher and GE-Proton) or a dedicated 64-bit Wine prefix with
      vkd3d-proton and DXVK, together with its native Linux Tauri launcher.
      Game files and optional GPU upscaler runtimes are not bundled.
    '';
    homepage = "https://github.com/skuza-oss/vodka";
    changelog = "https://github.com/skuza-oss/vodka/blob/main/CHANGELOG.md";
    license = lib.licenses.gpl3Plus;
    mainProgram = "vodka";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
