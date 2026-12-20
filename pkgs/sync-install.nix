{
  lib,
  vodka-portable,
  withCompilerDll ? false,
  d3dcompiler47 ? null,
}:

let
  portableRevision = builtins.hashString "sha256" (toString vodka-portable);
in
''
  sync_vodka_install() {
    local template="${vodka-portable}"
    local revision="${portableRevision}"
    local data_home="''${XDG_DATA_HOME:-$HOME/.local/share}"
    local root="''${VODKA_NIX_INSTALL_DIR:-$data_home/vodka/install}"

    if [[ "$root" != /* ]]; then
      echo "VODKA: install directory must be absolute: $root" >&2
      return 1
    fi
    root=$(realpath -m -- "$root")
    if [[ "$root" == "/" || "$root" == "$HOME" ]]; then
      echo "VODKA: refusing unsafe install directory: $root" >&2
      return 1
    fi

    # Refuse to clobber a non-empty unrelated directory that was never a VODKA install.
    if [[ -d "$root" && ! -f "$root/.nix-revision" && ! -f "$root/vodka.exe" ]]; then
      if [[ -n "$(ls -A -- "$root" 2>/dev/null)" ]]; then
        echo "VODKA: refusing to overwrite non-empty directory not managed by VODKA: $root" >&2
        echo "VODKA: set VODKA_NIX_INSTALL_DIR to an empty or dedicated directory." >&2
        return 1
      fi
    fi

    if [[ ! -f "$root/.nix-revision" || "$(cat "$root/.nix-revision")" != "$revision" ]]; then
      mkdir -p -- "$root"
      chmod u+w -- "$root"
      # Only refresh Nix-managed files; preserve user mods, fsr/, vodka-portable.txt, d3dcompiler_47.dll.
      rm -rf -- "$root/shader-replace" "$root/linux" "$root/licenses" "$root/scripts"
      rm -f -- "$root/vodka.exe" "$root/vodka-launcher"
      cp -rf --preserve=mode "$template"/. "$root"/
      chmod u+w -- "$root"
      chmod -R u+w -- "$root/shader-replace" "$root/linux" "$root/licenses" "$root/scripts"
      chmod u+w -- "$root/vodka.exe" "$root/vodka-launcher" "$root/LICENSE" "$root/README.md" "$root/CHANGELOG.md"
      printf '%s\n' "$revision" > "$root/.nix-revision"
    fi
''
+ lib.optionalString (withCompilerDll && d3dcompiler47 != null) ''
  if [[ ! -e "$root/d3dcompiler_47.dll" && ! -L "$root/d3dcompiler_47.dll" ]]; then
    install -m644 "${d3dcompiler47}/share/vodka/d3dcompiler_47.dll" "$root/d3dcompiler_47.dll"
  fi
''
+ ''
    VODKA_INSTALL_ROOT="$root"
  }
''
