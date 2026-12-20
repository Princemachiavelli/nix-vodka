{
  pkgs,
  nixosModule,
  vodka-d3d12-demo,
  vodka-xbox-shader-fixtures,
  vodka-xbox-d3d12x-demo,
  vodka-umu-launcher,
  winePackage ? null,
}:

let
  inherit (pkgs) lib;
  isx86_64 = pkgs.stdenv.hostPlatform.isx86_64;
  enableWine = isx86_64 && winePackage != null;
in
pkgs.testers.runNixOSTest {
  name = "vodka-e2e-xbox-shaders-${pkgs.stdenv.hostPlatform.linuxArch}";

  # On aarch64-linux, allow running on builders without nested /dev/kvm
  # (e.g. cloud ARM64 VMs) via QEMU TCG while still using KVM automatically
  # whenever /dev/kvm is present.
  requiredFeatures.kvm = lib.mkForce isx86_64;

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ nixosModule ];

      virtualisation = {
        memorySize = 6144;
        diskSize = 10240;
        cores = if isx86_64 then 4 else 8;
      }
      // lib.optionalAttrs isx86_64 {
        # Expose x86-64-v3 (AVX2, BMI1/2, FMA, F16C) required by vodka.exe.
        qemu.options = [
          "-cpu"
          "Haswell-v4"
        ];
      };

      programs.vodka = {
        enable = true;
        enableGraphics = true;
        proton.enable = true;
        wine.enable = enableWine;
      };

      services.xserver = {
        enable = true;
        displayManager.lightdm.enable = true;
        windowManager.icewm.enable = true;
        # Prevent X11 screensaver / DPMS from blanking the virtual display
        # during long QEMU TCG runs (>10 minutes).
        serverFlagsSection = ''
          Option "BlankTime" "0"
          Option "StandbyTime" "0"
          Option "SuspendTime" "0"
          Option "OffTime" "0"
        '';
      };
      services.displayManager.autoLogin = {
        enable = true;
        user = "alice";
      };

      users.users.alice = {
        isNormalUser = true;
        extraGroups = [
          "video"
          "render"
          "audio"
        ];
      };

      environment.systemPackages =
        with pkgs;
        [
          vodka-umu-launcher
          vulkan-tools
          xwininfo
          xprop
          xdotool
          xset
          (python3.withPackages (ps: [ ps.pillow ]))
        ]
        ++ lib.optionals enableWine [
          winePackage
        ];
    };

  testScript = ''
    import datetime
    import os
    import re
    import shlex
    import time

    ALICE_ENV = (
        "export DISPLAY=:0 "
        "XAUTHORITY=/home/alice/.Xauthority "
        "XDG_RUNTIME_DIR=/run/user/1000 "
        "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus "
        "WEBKIT_DISABLE_DMABUF_RENDERER=1;"
    )

    def run_alice(cmd, timeout=600):
        full = f"{ALICE_ENV} {cmd}"
        return machine.succeed(
            f"su - alice -c {shlex.quote(full)}",
            timeout=datetime.timedelta(seconds=timeout),
        )

    def check_screenshot_color(
        png_path, label, r_min, r_max, g_min, g_max, b_min, b_max, min_pixels=5000
    ):
        # Verify real rendered RGB pixels exist inside the captured X11 framebuffer.
        code = (
            "from PIL import Image\n"
            f"img = Image.open({png_path!r}).convert('RGB')\n"
            "w, h = img.size\n"
            "colors = img.getcolors(maxcolors=w * h + 1)\n"
            "matched = sum(\n"
            "    cnt for cnt, (r, g, b) in colors\n"
            f"    if {r_min} <= r <= {r_max} and {g_min} <= g <= {g_max} and {b_min} <= b <= {b_max}\n"
            ")\n"
            "top = sorted(colors, reverse=True)[:5]\n"
            f"print(f'{label}: size={{w}}x{{h}} unique_colors={{len(colors)}} matched_pixels={{matched}} top={{top}}')\n"
            f"assert matched >= {min_pixels}, f'{label}: expected >= {min_pixels} matching pixels, got {{matched}} (top={{top}})'\n"
        )
        out = machine.succeed(f"python3 - <<'PY'\n{code}\nPY")
        print(out.strip())

    def check_screenshot_non_blank(png_path, label, min_unique=12):
        code = (
            "from PIL import Image\n"
            f"img = Image.open({png_path!r}).convert('RGB')\n"
            "w, h = img.size\n"
            "colors = img.getcolors(maxcolors=w * h + 1)\n"
            f"print(f'{label}: size={{w}}x{{h}} unique_colors={{len(colors)}}')\n"
            f"assert len(colors) >= {min_unique}, f'{label}: frame looks blank (unique_colors={{len(colors)}})'\n"
        )
        out = machine.succeed(f"python3 - <<'PY'\n{code}\nPY")
        print(out.strip())

    def extract_vodka_translated_dxil(cache_shaders_dir, vs_out, ps_out):
        # Parse VODKA's VSH5 disk shader cache entries written by
        # `vodka.exe prepare-shaders --prepare-mode full` and extract the
        # emitted PC DXIL DXBC containers for HwStage::Vs (4) and HwStage::Ps (5).
        code = (
            "import os, struct\n"
            f"cache_dir = {cache_shaders_dir!r}\n"
            f"vs_out = {vs_out!r}\n"
            f"ps_out = {ps_out!r}\n"
            "stages_found = {}\n"
            "for root, _, files in os.walk(cache_dir):\n"
            "    for name in files:\n"
            "        p = os.path.join(root, name)\n"
            "        with open(p, 'rb') as f:\n"
            "            data = f.read()\n"
            "        idx = data.find(b'VSH5')\n"
            "        if idx < 0 or idx + 12 > len(data):\n"
            "            continue\n"
            "        stage, dxil_len = struct.unpack_from('<II', data, idx + 4)\n"
            "        dxil = data[idx + 12 : idx + 12 + dxil_len]\n"
            "        if len(dxil) != dxil_len or dxil[:4] != b'DXBC':\n"
            "            continue\n"
            "        stages_found.setdefault(stage, []).append((p, dxil))\n"
            "print('VSH5 cached stages:', {k: [len(d) for _, d in v] for k, v in sorted(stages_found.items())})\n"
            "assert 4 in stages_found, f'Missing translated Xbox VS (stage 4) in {cache_dir}: {list(stages_found)}'\n"
            "assert 5 in stages_found, f'Missing translated Xbox PS (stage 5) in {cache_dir}: {list(stages_found)}'\n"
            "assert 7 in stages_found and len(stages_found[7]) >= 3, f'Missing translated Xbox CS (stage 7) in {cache_dir}: {list(stages_found)}'\n"
            "with open(vs_out, 'wb') as f:\n"
            "    f.write(stages_found[4][0][1])\n"
            "with open(ps_out, 'wb') as f:\n"
            "    f.write(stages_found[5][0][1])\n"
            "print(f'Extracted VODKA-translated DXIL: VS={len(stages_found[4][0][1])}B PS={len(stages_found[5][0][1])}B')\n"
        )
        out = machine.succeed(f"python3 - <<'PY'\n{code}\nPY")
        print(out.strip())

    def assert_xbox_shader_logs(prefix, shader_info, translate_out, translate_w32, prepare_out, dry_run_out):
        print(f"=== {prefix} vodka.exe shader-info ===\n" + shader_info)
        print(f"=== {prefix} vodka.exe translate --pipelines --list ===\n" + translate_out)
        print(f"=== {prefix} vodka.exe translate --pipelines (Wave32) ===\n" + translate_w32)
        print(f"=== {prefix} vodka.exe prepare-shaders --prepare-mode full ===\n" + prepare_out)
        print(f"=== {prefix} vodka.exe run (Xbox PE dry-run bind) ===\n" + dry_run_out)

        assert "containers found       5" in shader_info, f"{prefix}: shader-info missing 5 containers"
        assert "with native code     5" in shader_info, f"{prefix}: shader-info missing 5 native Xbox shaders"
        assert "decoded programs     5" in shader_info, f"{prefix}: shader-info did not decode 5 programs"

        assert "programs     5 translated of 5" in translate_out, f"{prefix} (pipelines): expected 5 translated of 5"
        assert "2 emitted of 2 vertex and pixel programs; 0 validated, 2 pipelines" in translate_out, (
            f"{prefix} (pipelines): expected 2/2 VS+PS pipelines"
        )
        assert "3 emitted of 3 compute programs; 0 validated," in translate_out, (
            f"{prefix} (pipelines): expected 3/3 CS emitted"
        )
        # VS, PS, and Wave32 CS must compile real host D3D12 PSOs even on 8-lane lavapipe
        # (Wave64 CS shaders emit RequiredWaveSize=64, which needs 64-lane HW subgroups).
        for shader_name in ("xbox_vs_fullscreen.dxbc", "xbox_ps_solid.dxbc", "xbox_cs_wave32_uav.dxbc"):
            assert any(shader_name in line and "pipeline created" in line for line in translate_out.splitlines()), (
                f"{prefix} (pipelines): expected 'pipeline created' for {shader_name}"
            )

        # Simulated Wave32 host (without --pipelines, so host wave-size query does not override
        # LARP_HOST_MAX_WAVE=32): exercises Wave64->Wave32 LDS meetings on xbox_cs_lds and
        # lane-pair lowering on xbox_cs_wave64_loop.
        assert "programs     5 translated of 5" in translate_w32, f"{prefix} (wave32): expected 5 translated of 5"
        assert "2 emitted of 2 vertex and pixel programs" in translate_w32, f"{prefix} (wave32): expected 2/2 VS+PS emitted"
        assert "3 emitted of 3 compute programs" in translate_w32, f"{prefix} (wave32): expected 3/3 CS emitted"
        assert "LDS meetings 1 compute programs" in translate_w32, (
            f"{prefix} (wave32): expected Wave64->Wave32 LDS meetings on xbox_cs_lds"
        )

        assert "prepared     5/5 shaders" in prepare_out, f"{prefix}: prepare-shaders did not prepare 5/5"
        assert "3 pipelines, 0 skipped" in prepare_out or "5 pipelines, 0 skipped" in prepare_out, (
            f"{prefix}: prepare-shaders did not build VS+PS+CS pipelines"
        )

        clean_bind = re.sub(r"\x1b\[[0-9;]*m", "", dry_run_out)
        assert "console        Xbox Series X" in clean_bind, f"{prefix}: dry-run did not select Series X"
        assert "usable=96" in clean_bind and "refused=0" in clean_bind, (
            f"{prefix}: shader-replace failed to load 96 usable / 0 refused"
        )
        assert "0 missing" in clean_bind, f"{prefix}: Xbox PE HLE import binding had missing imports"

    def wait_for_marker_or_exit(marker_path, rc_path, timeout_sec):
        machine.wait_until_succeeds(
            f"test -f {shlex.quote(marker_path)} || test -f {shlex.quote(rc_path)}",
            timeout=datetime.timedelta(seconds=timeout_sec),
        )
        if machine.execute(f"test -f {shlex.quote(marker_path)}")[0] != 0:
            raise AssertionError(
                f"Process exited early (rc={machine.succeed(f'cat {shlex.quote(rc_path)}').strip()}) "
                f"before creating {marker_path}"
            )

    def win_path(posix_path):
        return "Z:" + posix_path.replace("/", "\\")

    enable_wine = ${if enableWine then "True" else "False"}
    t_scale = ${if isx86_64 then "1" else "4"}
    demo_exe = "${vodka-d3d12-demo}/bin/d3d12_demo.exe"
    xbox_shaders_dir = "${vodka-xbox-shader-fixtures}/share/vodka-xbox-shaders"
    xbox_pe_exe = "${vodka-xbox-d3d12x-demo}/bin/xbox_d3d12x_demo.exe"

    start_all()
    machine.wait_for_x()
    machine.wait_until_succeeds(
        "su - alice -c 'test -f /home/alice/.Xauthority && DISPLAY=:0 XAUTHORITY=/home/alice/.Xauthority xwininfo -root >/dev/null'",
        timeout=datetime.timedelta(seconds=90 * t_scale),
    )
    run_alice("xset s off -dpms s noblank || true")

    with subtest("Stage 0: Verify Vulkan (lavapipe) and VODKA CLI install"):
        vk = run_alice("vulkaninfo --summary")
        print(vk)
        assert "llvmpipe" in vk.lower() or "lavapipe" in vk.lower() or "deviceName" in vk
        run_alice("vodka-setup --check || true")

    with subtest("Stage 1: VODKA Tauri GUI (vodka-launcher) renders real frames"):
        run_alice("setsid -f bash -c 'vodka > /tmp/launcher.out 2> /tmp/launcher.err' </dev/null >/dev/null 2>&1")
        machine.wait_until_succeeds(
            f"su - alice -c {shlex.quote(ALICE_ENV + ' xdotool search --onlyvisible --name VODKA >/dev/null')}",
            timeout=datetime.timedelta(seconds=90 * t_scale),
        )
        machine.succeed("test -f /home/alice/.local/share/vodka/install/vodka.exe")
        machine.succeed("test -d /home/alice/.local/share/vodka/install/shader-replace")

        time.sleep(3 * t_scale)
        machine.screenshot("vodka_launcher_gui")
        machine.copy_from_host(f"{os.environ['out']}/vodka_launcher_gui.png", "/tmp/vodka_launcher.png")
        check_screenshot_non_blank("/tmp/vodka_launcher.png", "vodka-launcher-gui", min_unique=16)

        run_alice("pkill -TERM -x vodka-launcher || true")
        machine.wait_until_succeeds(
            "! pgrep -x vodka-launcher >/dev/null",
            timeout=datetime.timedelta(seconds=30 * t_scale),
        )
        launcher_err = machine.succeed("cat /tmp/launcher.err")
        print("launcher stderr:\n" + launcher_err)
        assert "Segmentation fault" not in launcher_err
        assert "not found" not in launcher_err

    if enable_wine:
        with subtest("Stage 2: Plain Wine + vkd3d-proton + DXVK translates and executes bona fide Xbox Series RDNA2 shaders"):
            out = run_alice("vodka-wine-setup /home/alice/.local/share/vodka/wine")
            print(out)
            machine.succeed("test -f /home/alice/.local/share/vodka/wine/drive_c/windows/system32/d3d12.dll")
            machine.succeed("test -f /home/alice/.local/share/vodka/wine/drive_c/windows/system32/d3d12core.dll")
            machine.succeed("test -f /home/alice/.local/share/vodka/wine/drive_c/windows/system32/dxgi.dll")

            run_alice("rm -rf /home/alice/demo-sync/wine-* && mkdir -p /home/alice/demo-sync/wine-cache /home/alice/demo-sync/wine-data")
            wine_env = (
                "WINEPREFIX=/home/alice/.local/share/vodka/wine "
                "WINEDLLOVERRIDES='d3d12,d3d12core,dxgi=n' "
                "VKD3D_FEATURE_LEVEL=12_2 "
                "VKD3D_SHADER_MODEL=6_6 "
                "LARP_SHADER_REPLACE='Z:\\home\\alice\\.local\\share\\vodka\\install\\shader-replace' "
                "LARP_CACHE_DIR='Z:\\home\\alice\\demo-sync\\wine-cache' "
                "LARP_DATA_DIR='Z:\\home\\alice\\demo-sync\\wine-data' "
            )
            vodka_win = "Z:\\home\\alice\\.local\\share\\vodka\\install\\vodka.exe"
            shaders_win = win_path(xbox_shaders_dir)
            xbox_pe_win = win_path(xbox_pe_exe)

            w_sinfo = run_alice(f"{wine_env} wine {shlex.quote(vodka_win)} shader-info --disasm {shlex.quote(shaders_win)} 2>/tmp/wine-sinfo.err")
            w_trans = run_alice(f"{wine_env} wine {shlex.quote(vodka_win)} translate --pipelines --list {shlex.quote(shaders_win)} 2>/tmp/wine-trans.err")
            w_tw32 = run_alice(f"{wine_env} LARP_HOST_MAX_WAVE=32 wine {shlex.quote(vodka_win)} translate --list {shlex.quote(shaders_win)} 2>/tmp/wine-tw32.err")
            w_prep = run_alice(f"{wine_env} wine {shlex.quote(vodka_win)} prepare-shaders --prepare-mode full {shlex.quote(shaders_win)} 2>/tmp/wine-prep.err")
            w_bind = run_alice(f"{wine_env} LARP_LOG=info wine {shlex.quote(vodka_win)} run {shlex.quote(xbox_pe_win)} 2>&1")

            assert_xbox_shader_logs("wine", w_sinfo, w_trans, w_tw32, w_prep, w_bind)

            # Extract VODKA's translated PC DXIL from the warmed VSH5 shader cache and
            # execute the translated Xbox RDNA2 VS+PS live on vkd3d-proton + lavapipe!
            extract_vodka_translated_dxil(
                "/home/alice/demo-sync/wine-cache/shaders",
                "/home/alice/demo-sync/wine-vs.dxil",
                "/home/alice/demo-sync/wine-ps.dxil",
            )

            run_alice("rm -f /tmp/wine-r1 /tmp/wine-a1 /tmp/wine-r2 /tmp/wine-a2 /tmp/wine-done /tmp/wine-demo.rc")
            run_alice(
                "setsid -f bash -c "
                + shlex.quote(
                    "export WINEPREFIX=/home/alice/.local/share/vodka/wine "
                    "WINEDLLOVERRIDES='d3d12,d3d12core,dxgi=n' "
                    "VKD3D_FEATURE_LEVEL=12_2 VKD3D_SHADER_MODEL=6_6 "
                    "VKD3D_DEBUG=warn; "
                    f"wine {shlex.quote(demo_exe)} "
                    "--vs-dxil 'Z:\\home\\alice\\demo-sync\\wine-vs.dxil' "
                    "--ps-dxil 'Z:\\home\\alice\\demo-sync\\wine-ps.dxil' "
                    "--ready1 'Z:\\tmp\\wine-r1' --ack1 'Z:\\tmp\\wine-a1' "
                    "--ready2 'Z:\\tmp\\wine-r2' --ack2 'Z:\\tmp\\wine-a2' "
                    "--done 'Z:\\tmp\\wine-done' "
                    "> /tmp/wine-demo.out 2> /tmp/wine-demo.err; echo $? > /tmp/wine-demo.rc"
                )
                + " </dev/null >/dev/null 2>&1"
            )

            try:
                machine.wait_for_file("/tmp/wine-r1", timeout=datetime.timedelta(seconds=120))
            except Exception:
                print("wine demo stdout:\n" + machine.succeed("cat /tmp/wine-demo.out || true"))
                print("wine demo stderr:\n" + machine.succeed("cat /tmp/wine-demo.err || true"))
                raise

            time.sleep(1)
            machine.screenshot("wine_xbox_shader_frame1_magenta")
            machine.copy_from_host(f"{os.environ['out']}/wine_xbox_shader_frame1_magenta.png", "/tmp/wine_frame1.png")
            check_screenshot_color("/tmp/wine_frame1.png", "wine-xbox-shader-magenta", 220, 255, 0, 40, 220, 255)
            run_alice("touch /tmp/wine-a1")

            machine.wait_for_file("/tmp/wine-r2", timeout=datetime.timedelta(seconds=120))
            time.sleep(1)
            machine.screenshot("wine_xbox_shader_frame2_cyan")
            machine.copy_from_host(f"{os.environ['out']}/wine_xbox_shader_frame2_cyan.png", "/tmp/wine_frame2.png")
            check_screenshot_color("/tmp/wine_frame2.png", "wine-xbox-shader-cyan", 0, 40, 220, 255, 220, 255)
            run_alice("touch /tmp/wine-a2")

            machine.wait_for_file("/tmp/wine-demo.rc", timeout=datetime.timedelta(seconds=60))
            rc = machine.succeed("cat /tmp/wine-demo.rc").strip()
            demo_out = machine.succeed("cat /tmp/wine-demo.out")
            demo_err = machine.succeed("cat /tmp/wine-demo.err")
            demo_done = machine.succeed("cat /tmp/wine-done")
            print("wine d3d12_demo stdout:\n" + demo_out)
            print("wine d3d12_demo stderr:\n" + demo_err)
            assert rc == "0", f"Wine Xbox-shader D3D12 demo exited with {rc}"
            assert "D3D12_DEMO_OK frames=20 xbox_shaders=1" in demo_done
            assert "D3D12_DEMO_ERROR" not in demo_err

    with subtest("Stage 3: Zero-download Proton (vodka-umu-run + GE-Proton + steamrt4) translates and executes bona fide Xbox Series RDNA2 shaders offline"):
        proton_env = run_alice("VODKA_RUNNER=proton vodka-run --print-env --config 2>&1 || true")
        print("proton vodka-run --print-env:\n" + proton_env)

        run_alice("rm -rf /home/alice/demo-sync/proton-* /tmp/proton-batch.rc && mkdir -p /home/alice/demo-sync/proton-cache /home/alice/demo-sync/proton-data")
        vodka_win = "Z:\\home\\alice\\.local\\share\\vodka\\install\\vodka.exe"
        shaders_win = win_path(xbox_shaders_dir)
        xbox_pe_win = win_path(xbox_pe_exe)
        demo_win = win_path(demo_exe)

        # Run all 5 bona fide VODKA Xbox shader verification commands AND live
        # GPU execution of VODKA's VSH5-cached translated DXIL inside a single
        # offline Proton/pressure-vessel container invocation (avoids paying a
        # second container/FEX startup).
        bat = "\r\n".join([
            "@echo off",
            # Pre-start Wine's desktop explorer asynchronously while vodka.exe
            # runs its CLI commands. Under slow QEMU TCG (aarch64 without KVM),
            # lazy explorer.exe startup on CreateWindowExA can exceed Wine's
            # 10s start_explorer timeout; warming it up here gives it minutes
            # to initialize winex11.drv with zero extra wall time.
            "set WINEDEBUG=err+winediag,err+x11drv,warn+x11drv,err+win",
            "start \"\" /b C:\\windows\\system32\\explorer.exe /desktop",
            "set WINEDEBUG=",
            "set LARP_SHADER_REPLACE=Z:\\home\\alice\\.local\\share\\vodka\\install\\shader-replace",
            "set LARP_CACHE_DIR=Z:\\home\\alice\\demo-sync\\proton-cache",
            "set LARP_DATA_DIR=Z:\\home\\alice\\demo-sync\\proton-data",
            f"\"{vodka_win}\" shader-info --disasm \"{shaders_win}\" > Z:\\home\\alice\\demo-sync\\proton-sinfo.txt 2>&1 || exit /b 11",
            f"\"{vodka_win}\" translate --pipelines --list \"{shaders_win}\" > Z:\\home\\alice\\demo-sync\\proton-trans.txt 2>&1 || exit /b 12",
            "set LARP_HOST_MAX_WAVE=32",
            f"\"{vodka_win}\" translate --list \"{shaders_win}\" > Z:\\home\\alice\\demo-sync\\proton-tw32.txt 2>&1 || exit /b 13",
            "set LARP_HOST_MAX_WAVE=",
            f"\"{vodka_win}\" prepare-shaders --prepare-mode full \"{shaders_win}\" > Z:\\home\\alice\\demo-sync\\proton-prep.txt 2>&1 || exit /b 14",
            "set LARP_LOG=info",
            f"\"{vodka_win}\" run \"{xbox_pe_win}\" > Z:\\home\\alice\\demo-sync\\proton-bind.txt 2>&1 || exit /b 15",
            "echo PROTON_XBOX_BATCH_OK > Z:\\home\\alice\\demo-sync\\proton-batch.ok",
            "set WINEDEBUG=err+winediag,err+x11drv,warn+x11drv,err+module",
            f"\"{demo_win}\" --shader-cache Z:\\home\\alice\\demo-sync\\proton-cache\\shaders --ready1 Z:\\home\\alice\\demo-sync\\proton-r1 --ack1 Z:\\home\\alice\\demo-sync\\proton-a1 --ready2 Z:\\home\\alice\\demo-sync\\proton-r2 --ack2 Z:\\home\\alice\\demo-sync\\proton-a2 --done Z:\\home\\alice\\demo-sync\\proton-done > Z:\\home\\alice\\demo-sync\\proton-demo-win.out 2>&1 || exit /b 16",
            "exit /b 0",
            "",
        ])
        machine.succeed(
            f"cat > /home/alice/demo-sync/proton-xbox-batch.bat <<'EOF'\n{bat}EOF\n"
            "chown alice:users /home/alice/demo-sync/proton-xbox-batch.bat"
        )

        run_alice(
            "setsid -f bash -c "
            + shlex.quote(
                "export UMU_LOG=debug VKD3D_FEATURE_LEVEL=12_2 VKD3D_SHADER_MODEL=6_6 VKD3D_DEBUG=warn; "
                "vodka-umu-run cmd.exe /c 'Z:\\home\\alice\\demo-sync\\proton-xbox-batch.bat' "
                "> /tmp/proton-vodka.out 2> /tmp/proton-vodka.err; echo $? > /tmp/proton-batch.rc"
            )
            + " </dev/null >/dev/null 2>&1"
        )

        try:
            wait_for_marker_or_exit(
                "/home/alice/demo-sync/proton-r1",
                "/tmp/proton-batch.rc",
                timeout_sec=300 * t_scale,
            )
        except Exception:
            print("proton batch stdout:\n" + machine.succeed("cat /tmp/proton-vodka.out || true"))
            print("proton batch stderr (filtered):\n" + machine.succeed("grep -iE 'x11|wayland|winediag|winex11|ldconfig|pressure-vessel|DISPLAY|XAUTHORITY|err:' /tmp/proton-vodka.err | tail -n 80 || true"))
            print("proton batch stderr (tail):\n" + machine.succeed("tail -n 120 /tmp/proton-vodka.err || true"))
            for fname in ["proton-sinfo.txt", "proton-trans.txt", "proton-tw32.txt", "proton-prep.txt", "proton-bind.txt", "proton-demo-win.out"]:
                print(f"=== {fname} ===\n" + machine.succeed(f"cat /home/alice/demo-sync/{fname} || true"))
            raise

        time.sleep(1 * t_scale)
        machine.screenshot("proton_xbox_shader_frame1_magenta")
        machine.copy_from_host(f"{os.environ['out']}/proton_xbox_shader_frame1_magenta.png", "/tmp/proton_frame1.png")
        check_screenshot_color("/tmp/proton_frame1.png", "proton-xbox-shader-magenta", 220, 255, 0, 40, 220, 255)
        run_alice("touch /home/alice/demo-sync/proton-a1")

        wait_for_marker_or_exit(
            "/home/alice/demo-sync/proton-r2",
            "/tmp/proton-batch.rc",
            timeout_sec=180 * t_scale,
        )
        time.sleep(1 * t_scale)
        machine.screenshot("proton_xbox_shader_frame2_cyan")
        machine.copy_from_host(f"{os.environ['out']}/proton_xbox_shader_frame2_cyan.png", "/tmp/proton_frame2.png")
        check_screenshot_color("/tmp/proton_frame2.png", "proton-xbox-shader-cyan", 0, 40, 220, 255, 220, 255)
        run_alice("touch /home/alice/demo-sync/proton-a2")

        machine.wait_for_file("/tmp/proton-batch.rc", timeout=datetime.timedelta(seconds=120 * t_scale))
        rc = machine.succeed("cat /tmp/proton-batch.rc").strip()
        p_err = machine.succeed("cat /tmp/proton-vodka.err")
        demo_win_out = machine.succeed("cat /home/alice/demo-sync/proton-demo-win.out || true")
        print("proton d3d12_demo output:\n" + demo_win_out)
        assert rc == "0", f"Proton Xbox-shader batch exited with {rc}\n{p_err[-2000:]}"
        assert "Downloading" not in p_err, f"Unexpected runtime download in umu-run: {p_err[-2000:]}"
        assert "An internet connection is required" not in p_err
        machine.succeed("test -f /home/alice/demo-sync/proton-batch.ok")

        p_sinfo = machine.succeed("cat /home/alice/demo-sync/proton-sinfo.txt")
        p_trans = machine.succeed("cat /home/alice/demo-sync/proton-trans.txt")
        p_tw32 = machine.succeed("cat /home/alice/demo-sync/proton-tw32.txt")
        p_prep = machine.succeed("cat /home/alice/demo-sync/proton-prep.txt")
        p_bind = machine.succeed("cat /home/alice/demo-sync/proton-bind.txt")
        assert_xbox_shader_logs("proton", p_sinfo, p_trans, p_tw32, p_prep, p_bind)
        extract_vodka_translated_dxil(
            "/home/alice/demo-sync/proton-cache/shaders",
            "/home/alice/demo-sync/proton-vs.dxil",
            "/home/alice/demo-sync/proton-ps.dxil",
        )

        demo_done = machine.succeed("cat /home/alice/demo-sync/proton-done")
        print("proton d3d12_demo done:\n" + demo_done)
        assert "D3D12_DEMO_OK frames=20 xbox_shaders=1" in demo_done
        assert "D3D12_DEMO_XBOX_PSO_OK" in demo_win_out
        assert "D3D12_DEMO_ERROR" not in demo_win_out

    with subtest("Stage 4: Watch system journal and dmesg for stack errors"):
        dmesg_segfaults = machine.succeed("dmesg | grep -iE 'segfault|general protection|kernel BUG|Oops:' || true")
        print("dmesg faults:\n" + dmesg_segfaults)
        assert dmesg_segfaults.strip() == "", f"Kernel/process faults detected:\n{dmesg_segfaults}"

        crit_logs = machine.succeed("journalctl -b -p crit..emerg --no-pager || true")
        print("critical journal logs:\n" + crit_logs)
  '';
}
