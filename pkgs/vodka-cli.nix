{
  lib,
  symlinkJoin,
  writeShellApplication,
  bash,
  coreutils,
  gnugrep,
  gnused,
  curl,
  cabextract,
  xdg-utils,
  vulkan-tools,
  umu-launcher,
  protonPackage,
  steamLinuxRuntime ? null,
  winePackage ? null,
  vodka-wine-setup ? null,
  vodka-portable,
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
  ];

  mkScriptWrapper =
    { name, script }:
    writeShellApplication {
      inherit name;
      runtimeInputs = runtimeTools;
      text = ''
        ${syncHelper}
        ${umuRuntimeHelper}
        sync_vodka_install
      ''
      + lib.optionalString enableProton ''
        if [[ "''${VODKA_RUNNER:-proton}" == "proton" && -z "''${PROTONPATH:-}" ]]; then
          export PROTONPATH="${protonPackage.steamcompattool}"
        fi
      ''
      + lib.optionalString (enableProton && steamLinuxRuntime != null) ''
        if [[ "''${VODKA_RUNNER:-proton}" == "proton" ]]; then
          if [[ -z "''${UMU_FOLDERS_PATH:-}" ]]; then
            prepare_vodka_umu_runtime
          else
            export UMU_RUNTIME_UPDATE="''${UMU_RUNTIME_UPDATE:-0}"
          fi
        fi
      ''
      + ''
        exec bash "$VODKA_INSTALL_ROOT/linux/${script}" "$@"
      '';
    };

  vodka-run = mkScriptWrapper {
    name = "vodka-run";
    script = "run.sh";
  };

  vodka-setup = mkScriptWrapper {
    name = "vodka-setup";
    script = "setup.sh";
  };

  vodka-umu-run = writeShellApplication {
    name = "vodka-umu-run";
    runtimeInputs = runtimeTools;
    text = ''
      ${umuRuntimeHelper}
      if [[ -z "''${PROTONPATH:-}" ]]; then
        export PROTONPATH="${protonPackage.steamcompattool}"
      fi
    ''
    + lib.optionalString (steamLinuxRuntime != null) ''
      if [[ -z "''${UMU_FOLDERS_PATH:-}" ]]; then
        prepare_vodka_umu_runtime
      else
        export UMU_RUNTIME_UPDATE="''${UMU_RUNTIME_UPDATE:-0}"
      fi
    ''
    + ''
      export GAMEID="''${GAMEID:-umu-default}"
      export WINEPREFIX="''${WINEPREFIX:-''${XDG_DATA_HOME:-$HOME/.local/share}/vodka/proton}"
      exec umu-run "$@"
    '';
  };
in
symlinkJoin {
  name = "vodka-cli-${version}";
  paths = [
    vodka-run
    vodka-setup
  ]
  ++ lib.optionals enableProton [
    vodka-umu-run
  ]
  ++ lib.optionals (enableWine && vodka-wine-setup != null) [
    vodka-wine-setup
  ];

  passthru = {
    inherit vodka-run vodka-setup;
  }
  // lib.optionalAttrs enableProton {
    inherit vodka-umu-run;
  };

  meta = {
    description = "CLI wrappers for VODKA on Linux (vodka-run, vodka-setup, vodka-wine-setup)";
    homepage = "https://github.com/skuza-oss/vodka";
    license = lib.licenses.gpl3Plus;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
