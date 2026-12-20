{
  lib,
  stdenv,
  stdenvNoCC,
  rustPlatform,
  rustToolchain,
  cargo,
  cargo-xwin,
  cacert,
  llvmPackages,
  directx-shader-compiler,
  python3,
  vodkaSrc,
  version,
  buildId,
  sourceCommit,
  xwinCacheHash ? "sha256-Yp2AwL9qxn4jmCH+jOdmecFYhQXleyLH1+FP3OJjozo=",
}:

let
  xwinCache = stdenvNoCC.mkDerivation {
    pname = "vodka-cargo-xwin-cache";
    version = "17";

    nativeBuildInputs = [
      cargo
      cargo-xwin
      cacert
    ];

    buildCommand = ''
      export HOME="$TMPDIR"
      export XWIN_CACHE_DIR="$TMPDIR/cache"
      cargo xwin cache xwin
      mkdir -p "$out"
      cp -a "$TMPDIR/cache/xwin" "$out/xwin"
    '';

    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = xwinCacheHash;
  };
in
stdenv.mkDerivation {
  pname = "vodka-runtime";
  inherit version;
  src = vodkaSrc;

  nativeBuildInputs = [
    rustToolchain
    rustPlatform.cargoSetupHook
    cargo-xwin
    llvmPackages.clang-unwrapped
    llvmPackages.llvm
    llvmPackages.lld
    directx-shader-compiler
    python3
  ];

  cargoDeps = rustPlatform.importCargoLock {
    lockFile = "${vodkaSrc}/Cargo.lock";
  };

  env = {
    VODKA_BUILD_ID = buildId;
    VODKA_SOURCE_COMMIT = sourceCommit;
    XWIN_ACCEPT_LICENSE = "1";
    DXC = lib.getExe' directx-shader-compiler "dxc";
    RUSTFLAGS = "-C target-cpu=x86-64-v3";
  };

  buildPhase = ''
    runHook preBuild
    export CARGO_HOME="$TMPDIR/cargo-home"
    mkdir -p "$TMPDIR/xwin-cache"
    cp -a "${xwinCache}/xwin" "$TMPDIR/xwin-cache/xwin"
    chmod u+w "$TMPDIR/xwin-cache" "$TMPDIR/xwin-cache/xwin"
    export XWIN_CACHE_DIR="$TMPDIR/xwin-cache"

    cargo xwin build \
      --locked \
      --offline \
      --release \
      --target x86_64-pc-windows-msvc \
      -p larp \
      -j "$NIX_BUILD_CORES"
    runHook postBuild
  '';

  installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin" "$out/share/vodka"
        install -m755 target/x86_64-pc-windows-msvc/release/vodka.exe "$out/bin/vodka.exe"
        cp -r target/shader-replace "$out/share/vodka/shader-replace"

        # Strip retired shaders matching upstream scripts/build-release.ps1 and compute
        # the exact shader-pack fingerprint checked by launcher/src-tauri/src/pcsetup.rs.
        python3 - "$out/share/vodka/shader-replace" "$out/share/vodka/shader-pack.sha256" <<'PY'
    import hashlib
    import re
    import sys
    from pathlib import Path

    shader_out = Path(sys.argv[1])
    digest_out = Path(sys.argv[2])

    retired_src = Path("crates/larp-gpu/src/retired_shaders.rs").read_text(encoding="utf-8")
    block = re.search(r"const\s+RETIRED\s*:[^=]+=\s*&\[(.*?)\];", retired_src, re.S)
    retired = set(re.findall(r'"([^"]+)"', block.group(1))) if block else set()

    for stem in retired:
        for p in shader_out.glob(f"{stem}.*"):
            if p.is_file():
                p.unlink()

    # Replicate launcher/src-tauri/build.rs shipped/release manifest + SHADOW_OD.
    shipped = set()
    for entry in Path("shaders/replace").iterdir():
        if not entry.is_file():
            continue
        ext = entry.suffix.lstrip(".").lower()
        if ext == "hlsl":
            shipped.add(entry.with_suffix(".dxil").name.lower())
        elif ext in {"views", "interface", "cbvs", "srvs", "tsrvs", "tuavs"}:
            shipped.add(entry.name.lower())

    release_names = [
        name for name in shipped
        if name.rsplit(".", 1)[0] not in retired
    ]
    release_names.append("nvidia-od/191ecaed66eea3b1.compute.dxil")
    release_names.sort()

    pack = hashlib.sha256()
    for name in release_names:
        path = shader_out / name
        data = path.read_bytes()
        if not (1 <= len(data) <= 16 * 1024 * 1024):
            raise SystemExit(f"Invalid shader size for {name}: {len(data)}")
        pack.update(name.encode("utf-8"))
        pack.update(b"\x00")
        pack.update(hashlib.sha256(data).digest())

    digest_out.write_text(pack.hexdigest() + "\n", encoding="utf-8")
    PY
        runHook postInstall
  '';

  passthru = {
    inherit xwinCache;
  };

  meta = {
    description = "Cross-compiled Windows D3D12 runtime and compiled replacement shaders for VODKA";
    homepage = "https://github.com/skuza-oss/vodka";
    license = lib.licenses.gpl3Plus;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
