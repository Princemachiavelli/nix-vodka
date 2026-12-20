{
  lib,
  stdenv,
  buildFHSEnv,
  umu-launcher,
  umu-launcher-unwrapped,
}:

let
  # Patch umu-launcher-unwrapped so that when UMU_RUNTIME_UPDATE=0 and a
  # pre-packaged read-only runtime (with .installed.ok) is present under
  # UMU_FOLDERS_PATH, umu-run performs zero network requests and zero writes
  # into the read-only Nix store runtime directory.
  umuLauncherUnwrappedOffline = umu-launcher-unwrapped.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/umu-launcher-offline.patch
    ];
  });
in
if stdenv.hostPlatform.isx86_64 then
  umu-launcher.override {
    umu-launcher-unwrapped = umuLauncherUnwrappedOffline;
  }
else
  # On aarch64-linux, nixpkgs' steam.buildRuntimeEnv cannot evaluate because it
  # pulls pkgsi686Linux. Mirror its 64-bit FHS environment (includeClosures,
  # privateTmp, /usr/sbin/ldconfig copy, xorg-locale, LIBGL_DRIVERS_PATH, and
  # host Vulkan/GL/X11/Wayland/D-Bus/udev libraries) so pressure-vessel and
  # GE-Proton11-17-aarch64's winex11.drv work identically to x86_64-linux.
  buildFHSEnv {
    pname = "umu-launcher";
    inherit (umuLauncherUnwrappedOffline) version;
    executableName = umuLauncherUnwrappedOffline.meta.mainProgram;
    privateTmp = true;
    includeClosures = true;

    targetPkgs =
      pkgs: with pkgs; [
        umuLauncherUnwrappedOffline
        bash
        coreutils
        file
        findutils
        glibc
        glibc.bin
        gnugrep
        gnused
        gnutar
        gzip
        xz
        which
        procps
        util-linux
        lsb-release
        pciutils
        usbutils
        xdg-utils
        libcap
        libxcrypt
        libGL
        libglvnd
        libdrm
        libgbm
        libva
        libvdpau
        udev
        libudev0-shim
        vulkan-loader
        vulkan-tools
        mesa
        wayland
        libxkbcommon
        libx11
        libxcomposite
        libxcursor
        libxext
        libxfixes
        libxi
        libxinerama
        libxrandr
        libxrender
        libxscrnsaver
        libxtst
        libxxf86vm
        libxcb
        (pkgs.runCommand "xorg-locale" { } ''
          mkdir -p $out
          ln -s ${libx11}/share $out/share
        '')
        dbus
        glib
        fontconfig
        freetype
        alsa-lib
        libpulseaudio
        pipewire
        nss
        nspr
        openssl
        zlib
        zstd
        curl
        stdenv.cc.cc.lib
      ];

    profile = ''
      unset GIO_EXTRA_MODULES
      export SDL_JOYSTICK_DISABLE_UDEV=1
      export GTK_IM_MODULE='xim'
      export LIBGL_DRIVERS_PATH=/run/opengl-driver/lib/dri
      export __EGL_VENDOR_LIBRARY_DIRS=/run/opengl-driver/share/glvnd/egl_vendor.d
      export LIBVA_DRIVERS_PATH=/run/opengl-driver/lib/dri
      export VDPAU_DRIVER_PATH=/run/opengl-driver/lib/vdpau

      tz="$(readlink -f /etc/localtime | grep -P -o '(?<=/zoneinfo/).*$' || true)"
      if [ -n "$tz" ]; then
        ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime
      fi
    '';

    extraBuildCommands = ''
      mkdir -p $out/usr/sbin
      cp -f $out/usr/bin/ldconfig $out/usr/sbin/ldconfig
    '';

    extraBwrapArgs = [
      "--bind /etc/zoneinfo /usr/share/zoneinfo"
      "--bind-try /tmp/dumps /tmp/dumps"
    ];

    runScript = lib.getExe umuLauncherUnwrappedOffline;
    dieWithParent = false;

    extraInstallCommands = ''
      ln -s "${umuLauncherUnwrappedOffline}/lib" "$out/lib"
      ln -s "${umuLauncherUnwrappedOffline}/share" "$out/share"
    '';

    meta = umuLauncherUnwrappedOffline.meta // {
      platforms = [ "aarch64-linux" ];
    };
  }
