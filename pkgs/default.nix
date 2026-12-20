{
  pkgs,
  vodkaSrc,
  sourceCommit ? "unknown",
  sourceDate ? "00000000000000",
  enableProton ? true,
  enableWine ? pkgs.stdenv.hostPlatform.isx86_64,
  protonPackage ? pkgs.proton-ge-bin,
  steamLinuxRuntime ? null,
  winePackage ? (if enableWine then pkgs.wineWow64Packages.staging else null),
  withCompilerDll ? false,
}:

let
  inherit (pkgs) lib;
  isx86_64 = pkgs.stdenv.hostPlatform.isx86_64;
  version = (builtins.fromJSON (builtins.readFile "${vodkaSrc}/launcher/package.json")).version;
  # Upstream validates VODKA_BUILD_ID as "<12-hex-commit>-<14-digit-UTC-timestamp>".
  commitPrefix =
    if builtins.stringLength sourceCommit >= 12 then
      builtins.substring 0 12 sourceCommit
    else
      "000000000000";
  buildId = "${commitPrefix}-${sourceDate}";

  rustToolchain = pkgs.rust-bin.fromRustupToolchainFile "${vodkaSrc}/rust-toolchain.toml";

  vodka-d3dcompiler-47 = pkgs.callPackage ./d3dcompiler-47.nix { };
  vodka-steam-linux-runtime =
    if steamLinuxRuntime != null then
      steamLinuxRuntime
    else
      pkgs.callPackage ./steam-linux-runtime.nix { };
  vodka-umu-launcher = pkgs.callPackage ./umu-launcher-offline.nix { };

  vodka-runtime = pkgs.callPackage ./vodka-runtime.nix {
    inherit
      rustToolchain
      vodkaSrc
      version
      buildId
      sourceCommit
      ;
  };

  vodka-launcher-ui = pkgs.callPackage ./vodka-launcher-ui.nix {
    inherit vodkaSrc version;
  };

  vodka-launcher = pkgs.callPackage ./vodka-launcher.nix {
    inherit
      rustToolchain
      vodkaSrc
      vodka-launcher-ui
      vodka-runtime
      version
      buildId
      sourceCommit
      ;
  };

  vodka-portable = pkgs.callPackage ./vodka-portable.nix {
    inherit
      vodkaSrc
      vodka-runtime
      vodka-launcher
      version
      ;
  };

  vodka-wine-setup =
    if enableWine && winePackage != null then
      pkgs.callPackage ./vodka-wine-setup.nix {
        inherit winePackage;
      }
    else
      null;

  vodka = pkgs.callPackage ./vodka.nix {
    inherit
      vodkaSrc
      vodka-portable
      vodka-wine-setup
      protonPackage
      winePackage
      version
      enableProton
      enableWine
      withCompilerDll
      ;
    umu-launcher = vodka-umu-launcher;
    steamLinuxRuntime = vodka-steam-linux-runtime;
    d3dcompiler47 = if withCompilerDll then vodka-d3dcompiler-47 else null;
  };

  vodka-cli = pkgs.callPackage ./vodka-cli.nix {
    inherit
      vodka-portable
      vodka-wine-setup
      protonPackage
      winePackage
      version
      enableProton
      enableWine
      withCompilerDll
      ;
    umu-launcher = vodka-umu-launcher;
    steamLinuxRuntime = vodka-steam-linux-runtime;
    d3dcompiler47 = if withCompilerDll then vodka-d3dcompiler-47 else null;
  };

  shell-tests =
    pkgs.runCommand "vodka-shell-tests-${version}"
      {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gnused
          pkgs.gnupatch
          pkgs.python3
          pkgs.shellcheck
        ];
      }
      ''
        cp -r "${vodkaSrc}" "$TMPDIR/src"
        chmod -R u+w "$TMPDIR/src"
        cd "$TMPDIR/src"

        for script in linux/*.sh linux/tests/*.sh; do
          tr -d '\r' < "$script" > "$script.lf"
          mv "$script.lf" "$script"
          chmod +x "$script"
        done
        patch -p1 < "${../patches/0003-allow-aarch64-proton.patch}"
        for script in linux/*.sh linux/tests/*.sh; do
          bash -n "$script"
        done
        shellcheck -x -e SC1007 linux/*.sh linux/tests/*.sh
        cat > "$TMPDIR/bad-dxc" <<EOF
        #!${pkgs.bash}/bin/bash
        exit 1
        EOF
        chmod +x "$TMPDIR/bad-dxc"
        substituteInPlace linux/tests/launcher.sh \
          --replace-fail '#!/usr/bin/env bash' '#!${pkgs.bash}/bin/bash' \
          --replace-fail 'PATH="$scratch/bin:/usr/bin:/bin"' 'PATH="$scratch/bin:$PATH:/usr/bin:/bin"' \
          --replace-fail '/bin/true' '${pkgs.coreutils}/bin/true' \
          --replace-fail '/bin/false' "$TMPDIR/bad-dxc"
        bash linux/tests/launcher.sh
        python3 -B -m unittest discover -v -s linux/tests
        touch "$out"
      '';

  devShell = pkgs.mkShell {
    name = "vodka-nix-dev";
    inputsFrom = [ vodka-launcher ];
    packages = [
      rustToolchain
      pkgs.cargo-xwin
      pkgs.xwin
      pkgs.llvmPackages.clang-unwrapped
      pkgs.llvmPackages.llvm
      pkgs.llvmPackages.lld
      pkgs.directx-shader-compiler
      pkgs.nodejs_24
      pkgs.pnpm_11
      pkgs.python3
      pkgs.shellcheck
      pkgs.nixfmt
      pkgs.curl
      pkgs.cabextract
      pkgs.xdg-utils
      pkgs.vulkan-tools
    ]
    ++ lib.optionals enableProton [
      vodka-umu-launcher
    ]
    ++ lib.optionals (enableWine && winePackage != null) [
      winePackage
    ]
    ++ lib.optionals (enableWine && vodka-wine-setup != null) [
      vodka-wine-setup
    ];

    env = {
      VODKA_BUILD_ID = "dev";
      VODKA_SOURCE_COMMIT = "dev";
    };

    shellHook = ''
      export DXC="${lib.getExe' pkgs.directx-shader-compiler "dxc"}"
      export RUSTFLAGS="''${RUSTFLAGS:--C target-cpu=x86-64-v3}"
    ''
    + lib.optionalString enableProton ''
      ${import ./prepare-umu-runtime.nix { steamLinuxRuntime = vodka-steam-linux-runtime; }}
      export PROTONPATH="''${PROTONPATH:-${protonPackage.steamcompattool}}"
      if [[ -z "''${UMU_FOLDERS_PATH:-}" ]]; then
        prepare_vodka_umu_runtime
      else
        export UMU_RUNTIME_UPDATE="''${UMU_RUNTIME_UPDATE:-0}"
      fi
    '';
  };
in
{
  packages = {
    default = vodka;
    inherit
      vodka
      vodka-cli
      vodka-portable
      vodka-runtime
      vodka-launcher
      vodka-launcher-ui
      vodka-steam-linux-runtime
      vodka-umu-launcher
      ;
  }
  // lib.optionalAttrs (isx86_64 && vodka-wine-setup != null) {
    inherit vodka-wine-setup;
  };

  unfreePackages = {
    inherit vodka-d3dcompiler-47;
  };

  apps = {
    default = {
      type = "app";
      program = lib.getExe vodka;
      meta.description = "Launch the VODKA desktop GUI";
    };
    vodka = {
      type = "app";
      program = lib.getExe vodka;
      meta.description = "Launch the VODKA desktop GUI";
    };
    vodka-run = {
      type = "app";
      program = "${vodka-cli}/bin/vodka-run";
      meta.description = "Run VODKA CLI via Proton (umu-run) or Wine";
    };
    vodka-setup = {
      type = "app";
      program = "${vodka-cli}/bin/vodka-setup";
      meta.description = "Check VODKA Linux setup or install d3dcompiler_47.dll";
    };
  }
  // lib.optionalAttrs (isx86_64 && vodka-wine-setup != null) {
    vodka-wine-setup = {
      type = "app";
      program = lib.getExe vodka-wine-setup;
      meta.description = "Initialize a dedicated 64-bit Wine prefix with vkd3d-proton and DXVK";
    };
  };

  checks = {
    default = vodka;
    inherit
      vodka
      vodka-cli
      vodka-portable
      vodka-runtime
      vodka-steam-linux-runtime
      vodka-umu-launcher
      shell-tests
      ;
  }
  // lib.optionalAttrs (isx86_64 && vodka-wine-setup != null) {
    inherit vodka-wine-setup;
  };

  inherit devShell;
}
