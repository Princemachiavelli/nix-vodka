{
  steamLinuxRuntime,
}:

let
  variant = steamLinuxRuntime.variant;
  runtimeRev = builtins.hashString "sha256" (toString steamLinuxRuntime);
in
''
  prepare_vodka_umu_runtime() {
    local store_root="${steamLinuxRuntime}"
    local variant="${variant}"
    local rev="${runtimeRev}"
    local cache_home="''${XDG_CACHE_HOME:-$HOME/.cache}"
    local shadow="$cache_home/vodka/umu-runtime/$variant-$rev"

    if [[ ! -f "$shadow/.ready" ]]; then
      local rt="$store_root/umu/$variant"
      local plat
      plat=$(basename "$(echo "$rt"/*_platform_*)")
      mkdir -p -- "$shadow/umu/$variant/$plat/files" "$shadow/umu/$variant/var"

      local e b
      for e in "$rt"/* "$rt"/.[!.]*; do
        [[ -e "$e" || -L "$e" ]] || continue
        b=$(basename -- "$e")
        case "$b" in
          "$plat"|var|umu|_v2-entry-point|run|run-in-*|pressure-vessel|pressure-vessel-*) continue ;;
        esac
        ln -sfn -- "$e" "$shadow/umu/$variant/$b"
      done
      # Copy the small shell entrypoints (~15 KiB) so `readlink -f "$0"` resolves
      # `here` to $shadow/umu/$variant, and copy pressure-vessel (~8-18 MiB) with
      # owner-writable mode bits so pressure-vessel-wrap creates writable
      # from-host/ directories when copying itself into var/tmp-*/usr/lib/.
      # The ~670 MiB platform payload remains symlinked into /nix/store.
      for e in "$rt"/_v2-entry-point "$rt"/run "$rt"/run-in-*; do
        [[ -f "$e" ]] || continue
        install -m755 "$e" "$shadow/umu/$variant/$(basename -- "$e")"
      done
      for e in "$rt"/pressure-vessel "$rt"/pressure-vessel-*; do
        [[ -d "$e" ]] || continue
        b=$(basename -- "$e")
        cp -a -- "$e" "$shadow/umu/$variant/$b"
        chmod -R u+w -- "$shadow/umu/$variant/$b"
      done
      ln -sfn -- _v2-entry-point "$shadow/umu/$variant/umu"
      for e in "$rt/$plat"/*; do
        [[ -e "$e" || -L "$e" ]] || continue
        b=$(basename -- "$e")
        [[ "$b" == "files" ]] && continue
        ln -sfn -- "$e" "$shadow/umu/$variant/$plat/$b"
      done
      for e in "$rt/$plat/files"/*; do
        [[ -e "$e" || -L "$e" ]] || continue
        b=$(basename -- "$e")
        # Copy the tiny top-level metadata files (manifest.dpkg*, ~25 KiB) because
        # pressure-vessel-wrap opens them with O_NOFOLLOW; symlink all payload dirs.
        if [[ -f "$e" && ! -L "$e" ]]; then
          install -m644 "$e" "$shadow/umu/$variant/$plat/files/$b"
        else
          ln -sfn -- "$e" "$shadow/umu/$variant/$plat/files/$b"
        fi
      done
      # pressure-vessel-wrap opens files/.ref O_RDWR for locking and writes
      # ephemeral container state under var/. Keep all payload binaries in /nix/store.
      : > "$shadow/umu/$variant/$plat/files/.ref"
      ln -sfn -- "$store_root/umu/umu-shim" "$shadow/umu/umu-shim"
      printf '%s\n' "$rev" > "$shadow/.ready"
    fi

    export UMU_FOLDERS_PATH="$shadow"
    export UMU_RUNTIME_UPDATE="''${UMU_RUNTIME_UPDATE:-0}"
    export PRESSURE_VESSEL_VARIABLE_DIR="''${PRESSURE_VESSEL_VARIABLE_DIR:-$shadow/umu/$variant/var}"
  }
''
