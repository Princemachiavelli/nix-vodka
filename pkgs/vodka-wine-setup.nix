{
  lib,
  writeShellApplication,
  coreutils,
  findutils,
  winePackage,
  vkd3d-proton,
  dxvk,
}:

writeShellApplication {
  name = "vodka-wine-setup";
  runtimeInputs = [
    coreutils
    findutils
    winePackage
  ];

  text = ''
    usage() {
      cat <<'EOF'
    Usage: vodka-wine-setup [PREFIX]

    Initializes or updates a dedicated 64-bit Wine prefix for VODKA (VODKA_RUNNER=wine)
    with native x64 vkd3d-proton (d3d12.dll, d3d12core.dll) and DXVK (dxgi.dll).

    Arguments:
      PREFIX   Target Wine prefix path.
               Defaults to $WINEPREFIX or ${"$"}{XDG_DATA_HOME:-$HOME/.local/share}/vodka/wine.
    EOF
    }

    if [[ "''${1:-}" == "-h" || "''${1:-}" == "--help" ]]; then
      usage
      exit 0
    fi
    if [[ $# -gt 1 ]]; then
      usage >&2
      exit 2
    fi

    data_home="''${XDG_DATA_HOME:-$HOME/.local/share}"
    prefix="''${1:-''${WINEPREFIX:-$data_home/vodka/wine}}"
    if [[ "$prefix" != /* ]]; then
      echo "vodka-wine-setup: prefix must be an absolute path: $prefix" >&2
      exit 1
    fi
    prefix=$(realpath -m -- "$prefix")

    proton_default=$(realpath -m -- "$data_home/vodka/proton")
    if [[ "$prefix" == "$proton_default" || "$prefix" == "$proton_default/"* ]]; then
      echo "vodka-wine-setup: refusing to mix plain Wine into the Proton prefix: $prefix" >&2
      exit 1
    fi

    echo "Initializing 64-bit Wine prefix at: $prefix"
    mkdir -p -- "$prefix"
    export WINEARCH=win64
    export WINEPREFIX="$prefix"
    export WINEDLLOVERRIDES="mscoree,mshtml="
    export DISPLAY=""

    wineboot -u
    wineserver -w

    mkdir -p -- "$prefix/dosdevices"
    if [[ ! -e "$prefix/dosdevices/z:" ]]; then
      ln -s / "$prefix/dosdevices/z:"
    fi

    sys32="$prefix/drive_c/windows/system32"
    if [[ ! -d "$sys32" ]]; then
      echo "vodka-wine-setup: expected $sys32 after wineboot" >&2
      exit 1
    fi

    vkd3d_dir="${vkd3d-proton.dll}"
    d3d12=$(find "$vkd3d_dir" -type f -name 'd3d12.dll' | head -n 1)
    d3d12core=$(find "$vkd3d_dir" -type f -name 'd3d12core.dll' | head -n 1)
    dxgi="${dxvk.bin}/x64/dxgi.dll"

    for dll in "$d3d12" "$d3d12core" "$dxgi"; do
      if [[ -z "$dll" || ! -f "$dll" ]]; then
        echo "vodka-wine-setup: missing expected DLL from Nix store: $dll" >&2
        exit 1
      fi
    done

    install -m644 "$d3d12" "$sys32/d3d12.dll"
    install -m644 "$d3d12core" "$sys32/d3d12core.dll"
    install -m644 "$dxgi" "$sys32/dxgi.dll"

    echo "Installed x64 vkd3d-proton (d3d12.dll, d3d12core.dll) and DXVK (dxgi.dll) into $sys32"
    echo
    echo "Next steps for plain Wine:"
    echo "  export VODKA_RUNNER=wine"
    echo "  export WINEPREFIX=\"$prefix\""
    echo "  vodka-setup --install-compiler   # if d3dcompiler_47.dll is not yet installed"
    echo "  vodka-setup --check"
  '';

  meta = {
    description = "Initialize a dedicated 64-bit Wine prefix with vkd3d-proton and DXVK for VODKA";
    homepage = "https://github.com/skuza-oss/vodka";
    license = lib.licenses.gpl3Plus;
    mainProgram = "vodka-wine-setup";
    platforms = [ "x86_64-linux" ];
  };
}
