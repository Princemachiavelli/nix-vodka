# vodka-nix

Nix flake and NixOS module for building and running [VODKA](https://github.com/skuza-oss/vodka) on NixOS (`x86_64-linux` and `aarch64-linux`) from source:
- **`x86_64-linux`**: both zero-download **Proton** (`umu-launcher` + `GE-Proton11-17` + pre-packaged `steamrt4`) and **plain Wine** (`wineWow64Packages.staging` + x64 `vkd3d-proton` + x64 `DXVK`).
- **`aarch64-linux`**: native ARM64 Tauri launcher + zero-download **Proton** (native ARM64 `umu-launcher` FHS + `GE-Proton11-17-aarch64` with bundled FEX-Emu + pre-packaged `steamrt4-arm64`).

> **Note:** Game files and optional proprietary GPU upscaler DLLs (FSR/DLSS/Streamline/XeSS) are **not** bundled. You must supply your own game files and a Vulkan GPU driver exposing Shader Model 6.6 and enhanced barriers (plus an x86-64-v3/AVX2 CPU on `x86_64-linux`, or FEX-Emu via `GE-Proton11-17-aarch64` on `aarch64-linux`).

---

## What This Flake Builds & Wires Together

Outputs are provided for both `x86_64-linux` and `aarch64-linux` (plain Wine outputs are `x86_64-linux` only; `aarch64-linux` uses native ARM64 `vodka-launcher` + `GE-Proton11-17-aarch64` with bundled FEX-Emu + `steamrt4-arm64`):

| Output | Description |
|---|---|
| `packages.<system>.default` / `vodka` | Wrapped native Linux Tauri launcher (`vodka`) + `.desktop` entry & icon. Syncs a writable install mirror at `$XDG_DATA_HOME/vodka/install`, prepares the local `steamrt4` shadow (zero runtime downloads), puts `umu-launcher`, `curl`, `cabextract`, `xdg-utils`, and `vulkaninfo` (plus `wine` and `vodka-wine-setup` on `x86_64-linux`) on `PATH`, and defaults `PROTONPATH` to `pkgs.proton-ge-bin.steamcompattool`. |
| `packages.<system>.vodka-cli` | Terminal wrappers: `vodka-run` (`linux/run.sh`), `vodka-setup` (`linux/setup.sh`), `vodka-umu-run`, and (on `x86_64-linux`) `vodka-wine-setup`. |
| `packages.x86_64-linux.vodka-wine-setup` | Initializes a dedicated 64-bit Wine prefix (`~/.local/share/vodka/wine`) with `Z: -> /` and installs real x64 PE DLLs from `pkgs.vkd3d-proton.dll` (`d3d12.dll`, `d3d12core.dll`) and `pkgs.dxvk` (`dxgi.dll`). |
| `packages.<system>.vodka-portable` | Immutable portable layout (`vodka-launcher`, `vodka.exe`, `shader-replace/`, `linux/`, `licenses/`). |
| `packages.<system>.vodka-runtime` | Cross-compiled `vodka.exe` (`cargo-xwin` -> `x86_64-pc-windows-msvc`) + `dxc`-compiled `shader-replace/*.dxil` + computed shader-pack SHA-256. |
| `packages.<system>.vodka-launcher` | Patched native Linux Tauri binary (resolves `bash`, `realpath`, `xdg-open`, `nvidia-smi` via `PATH`). |
| `packages.<system>.vodka-steam-linux-runtime` | Pre-packaged Steam Linux Runtime 4 (`steamrt4` on `x86_64-linux`, `steamrt4-arm64` on `aarch64-linux`) with `.installed.ok` and `umu-shim` so `umu-run` performs **zero runtime downloads**. |
| `packages.<system>.vodka-umu-launcher` | `umu-launcher` patched to skip network checks and runtime updates when `UMU_RUNTIME_UPDATE=0` and a pre-packaged runtime is present under `UMU_FOLDERS_PATH`. Uses `steam.buildRuntimeEnv` on `x86_64-linux` and an equivalent native 64-bit FHS environment on `aarch64-linux`. |
| `packages.<system>.vodka-xbox-shader-fixtures` | Bona fide Xbox Series (Scarlett / RDNA2 / GFX10) `DXBC → DXIL(XDAT → XBCH v3 → zlib → FSSM v0x101 → GFX10 ISA)` + `OSG1` shader containers (`VS`, `PS`, Wave32 `CS`, Wave64 `CS` + LDS, Wave64 `CS` divergent loop + LDS atomic). |
| `packages.<system>.vodka-xbox-d3d12x-demo` | Synthetic Xbox Series x64 PE (`xbox_d3d12x_demo.exe`) importing `D3D12XboxCreateDevice` & `D3D12SerializeRootSignature` from `d3d12_xs.dll` for `vodka.exe run` PE loading and HLE binding verification. |
| `packages.<system>.vodka-d3d12-demo` | Win64 Direct3D 12 swapchain harness (`d3d12_demo.exe`) cross-compiled with MinGW-w64 that loads VODKA's translated PC DXIL directly from VODKA's `VSH5` shader cache (`--shader-cache` / `--vs-dxil` + `--ps-dxil`), clears to black, and renders fullscreen frames shaded by VODKA's translated Xbox RDNA2 VS + PS. |
| `checks.<system>.shell-tests` | Upstream `linux/tests/*.sh` (`shellcheck`, `bash -n`, launcher & Python unittest suite) with `aarch64` Proton support. |
| `checks.<system>.vm-test` | End-to-end offline NixOS VM test (`testers.runNixOSTest`) verifying: (0) Vulkan `lavapipe` + `vodka-setup --check`; (1) native Tauri `vodka-launcher` GUI real frames; (2, `x86_64-linux`) plain Wine + `vkd3d-proton` + `DXVK` running all 5 `vodka.exe` Xbox shader commands and live GPU execution of VODKA's translated Xbox VS+PS (`magenta -> cyan`); (3) zero-download Proton (`vodka-umu-run` + `GE-Proton` + `steamrt4`/`steamrt4-arm64`) running all 5 `vodka.exe` Xbox shader commands (`shader-info --disasm`, `translate --pipelines --list`, Wave64→Wave32 `LDS meetings`, `prepare-shaders --prepare-mode full` `VSH5` cache, `run` Xbox PE HLE bind) and live GPU execution of VODKA's translated Xbox VS+PS (`120,000/120,000` pixel-exact `magenta -> cyan` frames); (4) clean `dmesg` and `journalctl`. |
| `legacyPackages.<system>.vodka-d3dcompiler-47` | Opt-in unfree derivation extracting the hash-verified Microsoft Windows SDK x64 `d3dcompiler_47.dll` (buildable with `NIXPKGS_ALLOW_UNFREE=1 nix build --impure .#vodka-d3dcompiler-47`). |
| `nixosModules.default` | Declarative `programs.vodka.*` NixOS module. |
| `devShells.<system>.default` | Development shell with pinned Rust toolchain, `cargo-xwin`, LLVM, `dxc`, Node 24, pnpm 11, and runtime tools. |

---

## Running the Bona Fide Xbox Shader VM Tests

```bash
# x86_64-linux (all checks including 4-stage KVM VM test: GUI + plain Wine + zero-download Proton)
nix flake check

# aarch64-linux (unit/shell tests + offline ARM64 VM test with GE-Proton11-17-aarch64 + FEX-Emu + steamrt4-arm64)
nix build .#checks.aarch64-linux.shell-tests .#checks.aarch64-linux.vm-test --no-link
```

---

## Quick Start

### Option 1: Run directly with Flakes (Proton — recommended)

```bash
# 1. Verify Vulkan hardware GPU first
vulkaninfo --summary

# 2. Launch the VODKA desktop GUI (defaults to umu-launcher + GE-Proton)
nix run .
```

Inside the launcher:
1. Select your game executable/folder.
2. Open **System** -> confirm **Proton** is selected -> **Check setup**.
3. Click **Install shader compiler…** to review the Microsoft Windows SDK license and install `d3dcompiler_47.dll` into `$XDG_DATA_HOME/vodka/install/`.
4. Run **Prepare shaders**, then **Play**.

### Terminal workflow (Proton)

```bash
nix run .#vodka-setup -- --install-compiler
nix run .#vodka-setup -- --check
nix run .#vodka-run -- --dry-run /path/to/title -- --console series-s
nix run .#vodka-run -- --prepare full /path/to/title
LARP_FRAME_GENERATION=off nix run .#vodka-run -- /path/to/title -- --console series-s
```

### Option 2: Plain Wine (`VODKA_RUNNER=wine`)

Never share the same prefix between Proton and plain Wine. Bootstrap a dedicated 64-bit Wine prefix with native x64 `vkd3d-proton` and `DXVK`:

```bash
nix run .#vodka-wine-setup
# (or pass a custom prefix path: nix run .#vodka-wine-setup -- "$HOME/.local/share/vodka/wine")

export VODKA_RUNNER=wine
export WINEPREFIX="$HOME/.local/share/vodka/wine"
nix run .#vodka-setup -- --install-compiler
nix run .#vodka-setup -- --check
nix run .#vodka-run -- --dry-run /path/to/title -- --console series-s
```

### Option 3: NixOS Module

In your system `flake.nix`:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    vodka-nix.url = "github:Princemachiavelli/nix-vodka";
  };

  outputs = { nixpkgs, vodka-nix, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        vodka-nix.nixosModules.default
        {
          programs.vodka = {
            enable = true;
            # Both runners are enabled by default:
            proton.enable = true;       # umu-launcher + pkgs.proton-ge-bin
            wine.enable = true;         # wineWow64Packages.staging + vkd3d-proton + dxvk
            # Optional: auto-bundle Microsoft SDK d3dcompiler_47.dll (unfree):
            # withCompilerDll = true;
          };
        }
      ];
    };
  };
}
```

---

## State Directories (Mutable, Outside `/nix/store`)

* **Writable install mirror:** `${XDG_DATA_HOME:-~/.local/share}/vodka/install` (override with `VODKA_NIX_INSTALL_DIR`)
* **Proton prefix:** `${XDG_DATA_HOME:-~/.local/share}/vodka/proton`
* **Wine prefix:** `${XDG_DATA_HOME:-~/.local/share}/vodka/wine`
* **Saves:** `${XDG_DATA_HOME:-~/.local/share}/vodka/data`
* **Cache / logs:** `${XDG_CACHE_HOME:-~/.cache}/vodka`
* **Config:** `${XDG_CONFIG_HOME:-~/.config}/vodka/launcher-config.json`

Updating this flake refreshes `vodka-launcher`, `vodka.exe`, `shader-replace/`, and `linux/` in the install mirror while preserving user-installed `d3dcompiler_47.dll`, `fsr/`, `vodka-portable.txt`, and mods.

---

## Updating Upstream VODKA

1. Update the `vodka-src` URL/tag in `flake.nix` and run `nix flake update vodka-src`.
2. If `launcher/pnpm-lock.yaml` changed, update `pnpmDepsHash` in `pkgs/vodka-launcher-ui.nix`.
3. Verify patches in `patches/` and run `nix flake check`.
