{
  rust-overlay,
  vodka-src,
}:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.vodka;
  isx86_64 = pkgs.stdenv.hostPlatform.isx86_64;
  isAarch64 = pkgs.stdenv.hostPlatform.isAarch64;

  pkgsWithRust = pkgs.extend rust-overlay.overlays.default;

  vodkaOutputs = import ../pkgs {
    pkgs = pkgsWithRust;
    vodkaSrc = vodka-src;
    sourceCommit = vodka-src.rev or "0000000000000000000000000000000000000000";
    sourceDate = vodka-src.lastModifiedDate or "00000000000000";
    enableProton = cfg.proton.enable;
    enableWine = cfg.wine.enable;
    protonPackage = cfg.proton.package;
    steamLinuxRuntime = cfg.proton.runtimePackage;
    winePackage = if cfg.wine.enable then cfg.wine.package else null;
    withCompilerDll = cfg.withCompilerDll;
  };
in
{
  options.programs.vodka = {
    enable = lib.mkEnableOption "VODKA Xbox Series D3D12 compatibility layer and desktop launcher";

    enableGraphics = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Enable Vulkan/OpenGL graphics support required by VODKA, Proton, and
        the Steam Linux Runtime (also enables 32-bit graphics on x86_64-linux).
      '';
    };

    proton = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the recommended Proton runner (umu-launcher + GE-Proton + pre-packaged steamrt4).";
      };

      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.proton-ge-bin;
        defaultText = lib.literalExpression "pkgs.proton-ge-bin";
        description = ''
          Proton compatibility tool derivation exposing a `steamcompattool` output
          (GE-Proton 11-16 or newer recommended; uses GE-Proton11-17-aarch64 with
          FEX-Emu on aarch64-linux).
        '';
      };

      runtimePackage = lib.mkOption {
        type = lib.types.nullOr lib.types.package;
        default = null;
        description = ''
          Optional override for the pre-packaged Steam Linux Runtime (`UMU_FOLDERS_PATH`)
          used by `umu-launcher`. When `null` (default), uses this flake's pre-packaged
          `vodka-steam-linux-runtime` (`steamrt4` on x86_64-linux, `steamrt4-arm64` on
          aarch64-linux) so zero runtime downloads occur.
        '';
      };

      linkSteamCompat = lib.mkOption {
        type = lib.types.bool;
        default = isx86_64;
        description = ''
          When Steam is enabled (`programs.steam.enable`), also register
          `programs.vodka.proton.package` in `programs.steam.extraCompatPackages`.
        '';
      };
    };

    wine = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = isx86_64;
        defaultText = lib.literalExpression "pkgs.stdenv.hostPlatform.isx86_64";
        description = ''
          Enable the plain Wine runner support (`VODKA_RUNNER=wine`) including
          `vodka-wine-setup` with native x64 vkd3d-proton and DXVK. Enabled by
          default on x86_64-linux only (use Proton/FEX on aarch64-linux).
        '';
      };

      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.wineWow64Packages.staging;
        defaultText = lib.literalExpression "pkgs.wineWow64Packages.staging";
        description = "Wine package used for the optional plain-Wine runner.";
      };
    };

    withCompilerDll = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Pre-install the hash-verified Microsoft Windows SDK x64 `d3dcompiler_47.dll`
        into VODKA's writable install directory automatically.

        Requires `nixpkgs.config.allowUnfree = true` (or allowing `vodka-d3dcompiler-47`)
        and implies acceptance of the Microsoft Windows SDK license terms.
        When false (default), install it interactively via the launcher UI or
        `vodka-setup --install-compiler`.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = vodkaOutputs.packages.vodka;
      defaultText = lib.literalExpression "vodkaOutputs.packages.vodka";
      description = "The VODKA desktop launcher package to install.";
    };

    cliPackage = lib.mkOption {
      type = lib.types.package;
      default = vodkaOutputs.packages.vodka-cli;
      defaultText = lib.literalExpression "vodkaOutputs.packages.vodka-cli";
      description = "The VODKA CLI wrappers package (`vodka-run`, `vodka-setup`, and on x86_64 `vodka-wine-setup`).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.proton.enable || cfg.wine.enable;
        message = "programs.vodka: enable at least one runner (`proton.enable` or `wine.enable`).";
      }
      {
        assertion = isx86_64 || isAarch64;
        message = "programs.vodka: VODKA requires x86_64-linux or aarch64-linux.";
      }
      {
        assertion = !(isAarch64 && cfg.wine.enable);
        message = "programs.vodka: plain Wine runner (`wine.enable`) is x86_64-linux only; use `proton.enable = true` (GE-Proton + FEX) on aarch64-linux.";
      }
    ];

    hardware.graphics = lib.mkIf cfg.enableGraphics (
      {
        enable = lib.mkDefault true;
      }
      // lib.optionalAttrs isx86_64 {
        enable32Bit = lib.mkDefault true;
      }
    );

    programs.steam.extraCompatPackages = lib.mkIf (
      isx86_64 && cfg.proton.enable && cfg.proton.linkSteamCompat && config.programs.steam.enable
    ) [ cfg.proton.package ];

    environment.systemPackages = [
      cfg.package
      cfg.cliPackage
    ];
  };
}
