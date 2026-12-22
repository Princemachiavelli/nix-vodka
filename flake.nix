{
  description = "NixOS flake for VODKA (Xbox Series D3D12 compatibility layer) on x86_64-linux and aarch64-linux with zero-download Proton (umu + GE-Proton + steamrt4) and x86_64 plain Wine (vkd3d-proton + DXVK)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    vodka-src = {
      url = "github:skuza-oss/vodka/v0.9.0";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      rust-overlay,
      vodka-src,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = lib.genAttrs systems;

      sourceCommit = vodka-src.rev or "0000000000000000000000000000000000000000";
      sourceDate = vodka-src.lastModifiedDate or "00000000000000";

      nixosModule = import ./modules/nixos.nix {
        inherit rust-overlay vodka-src;
      };

      perSystem = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ rust-overlay.overlays.default ];
          };
          outputs = import ./pkgs {
            inherit
              pkgs
              sourceCommit
              sourceDate
              ;
            vodkaSrc = vodka-src;
          };
          vodka-d3d12-demo = pkgs.callPackage ./tests/d3d12-demo { };
          vodka-xbox-shader-fixtures = pkgs.callPackage ./tests/xbox-shader-fixture { };
          vodka-xbox-d3d12x-demo = pkgs.callPackage ./tests/xbox-d3d12x-demo { };
          vm-test = import ./tests/vm-test.nix {
            inherit
              pkgs
              nixosModule
              vodka-d3d12-demo
              vodka-xbox-shader-fixtures
              vodka-xbox-d3d12x-demo
              ;
            vodka-umu-launcher = outputs.packages.vodka-umu-launcher;
            winePackage = if pkgs.stdenv.hostPlatform.isx86_64 then pkgs.wineWow64Packages.staging else null;
          };
        in
        {
          packages = outputs.packages // {
            inherit
              vodka-d3d12-demo
              vodka-xbox-shader-fixtures
              vodka-xbox-d3d12x-demo
              ;
          };
          legacyPackages = outputs.unfreePackages;
          apps = outputs.apps;
          checks = outputs.checks // {
            inherit vm-test;
          };
          devShells.default = outputs.devShell;
          formatter = pkgs.nixfmt;
        }
      );
    in
    {
      overlays.default =
        final: prev:
        let
          pkgsWithRust = if final ? rust-bin then final else final.extend rust-overlay.overlays.default;
          built = import ./pkgs {
            pkgs = pkgsWithRust;
            vodkaSrc = vodka-src;
            inherit sourceCommit sourceDate;
          };
        in
        built.packages // built.unfreePackages;

      packages = forAllSystems (s: perSystem.${s}.packages);
      legacyPackages = forAllSystems (s: perSystem.${s}.legacyPackages);
      apps = forAllSystems (s: perSystem.${s}.apps);
      checks = forAllSystems (s: perSystem.${s}.checks);
      devShells = forAllSystems (s: perSystem.${s}.devShells);
      formatter = forAllSystems (s: perSystem.${s}.formatter);

      nixosModules.default = nixosModule;
    };
}
