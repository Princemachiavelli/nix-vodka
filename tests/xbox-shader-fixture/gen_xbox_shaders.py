#!/usr/bin/env python3
"""
Generate bona fide Xbox Series (Scarlett / RDNA2 / GFX10) DXBC shader containers
(DXBC -> DXIL part -> XDAT -> XBCH v3 -> zlib -> FSSM v0x101 -> GFX10 ISA).

These containers exercise VODKA's full Xbox shader pipeline:
  1. xbox_cs_lds.dxbc         - Wave64 GFX10 compute shader with root constants,
                                descriptor table UAV load/store, v_mbcnt, and LDS.
  2. xbox_cs_wave64_loop.dxbc - Wave64 GFX10 compute shader with divergent EXEC loop
                                and LDS atomic (exercises Wave64->Wave32 lane-pairing).
  3. xbox_vs_fullscreen.dxbc  - Wave32 GFX10 vertex shader computing fullscreen triangle
                                clip positions from SV_VertexID (v0) via GFX10 ALU + exp pos0.
  4. xbox_ps_solid.dxbc       - Wave32 GFX10 pixel shader reading RGBA color from root
                                constants (s0..s3) and exporting to mrt0 via exp mrt0.
"""

import hashlib
import os
import struct
import sys
import zlib

ABSENT = 0xDEADBEEF_DEADBEEF

# FSSM slot offsets in payload (matches crates/larp-shader/src/native.rs)
SLOT_OFFSETS = {
    "vs": 0x28,
    "ps": 0x30,
    "cs": 0x60,
}

# RootType values (matches RootType::from_raw)
ROOT_CONSTANTS = 0
ROOT_DESCRIPTOR = 1
ROOT_TABLE = 3

# ResourceType values
RES_SRV = 0
RES_SAMPLER = 1
RES_CBV = 2
RES_UAV = 3

# Record flags
FLAG_WAVE32 = 1 << 5

# GFX10 instruction helpers
def vop1(op: int, vdst: int, src0: int) -> int:
    return 0x7E00_0000 | ((vdst & 0xFF) << 17) | ((op & 0xFF) << 9) | (src0 & 0x1FF)

def vop2(op: int, vdst: int, src0: int, vsrc1: int) -> int:
    return ((op & 0x3F) << 25) | ((vdst & 0xFF) << 17) | ((vsrc1 & 0xFF) << 9) | (src0 & 0x1FF)

def exp_inst(target: int, v0: int, v1: int, v2: int, v3: int, en: int = 0xF, done: bool = True, vm: bool = False) -> list[int]:
    w0 = (0x3E << 26) | ((1 if vm else 0) << 12) | ((1 if done else 0) << 11) | ((target & 0x3F) << 4) | (en & 0xF)
    w1 = ((v3 & 0xFF) << 24) | ((v2 & 0xFF) << 16) | ((v1 & 0xFF) << 8) | (v0 & 0xFF)
    return [w0, w1]

V_MOV_B32 = 0x01
V_CVT_F32_U32 = 0x06
V_ADD_F32 = 0x03
V_LSHLREV_B32 = 0x1A
V_AND_B32 = 0x1B
S_ENDPGM = 0xBF81_0000

# Inline constants
INLINE_0 = 128        # 0 / 0.0f
INLINE_1 = 129        # int 1
INLINE_2 = 130        # int 2
INLINE_F1 = 242       # 1.0f
INLINE_FM1 = 243      # -1.0f


def pack_root_param(root_type: int, table_offset: int, sgprs: int, base_reg: int, user_data: int, slot: int) -> bytes:
    return struct.pack("<IIIIBBH", root_type, table_offset, sgprs, base_reg, user_data, slot, 0)


def pack_used_resource(kind: int, root_type: int, table_offset: int, lower_bound: int, stride: int, dwords: int, user_data: int, slot: int) -> bytes:
    return struct.pack("<BBHIIIBBBB", kind, root_type, 0, table_offset, lower_bound, stride, dwords, user_data, slot, 0)


def build_fssm(stage: str, wave64: bool, vgprs: int, layout: list[bytes], used: list[bytes], stage_data: bytes, code_words: list[int]) -> bytes:
    # Header table: +0x00 graphics_slot_count (6), +0x08..+0x68 slot offsets (12 u64s = 0x68 bytes -> pad to 0x70)
    header_len = 0x70
    record_offset = header_len
    record_size = 0x54

    # Stage data immediately follows the 0x54-byte record
    after_stage = record_offset + record_size + len(stage_data)
    # Align to 16 bytes
    after_stage = (after_stage + 15) & ~15

    layout_blob = b"".join(layout)
    used_blob = b"".join(used)
    code_blob = b"".join(struct.pack("<I", w) for w in code_words)

    layout_offset = after_stage
    used_offset = layout_offset + len(layout_blob)
    code_offset = (used_offset + len(used_blob) + 15) & ~15
    total_payload = code_offset + len(code_blob)

    payload = bytearray(total_payload)
    # graphics slot count = 6
    struct.pack_into("<Q", payload, 0x00, 6)
    # Initialize all slots 0x08..0x68 to ABSENT
    for off in range(0x08, 0x68, 8):
        struct.pack_into("<Q", payload, off, ABSENT)
    struct.pack_into("<Q", payload, SLOT_OFFSETS[stage], record_offset)

    # Record at record_offset (0x54 bytes):
    # +0x00 u64 code_offset
    # +0x08 u64 code_size
    # +0x14 u32 flags (bit 5 = wave32)
    # +0x28 u64 layout_offset
    # +0x30 u64 used_offset
    # +0x38 u32 layout_count
    # +0x3c u32 used_count
    # +0x50 u32 regs (bits 0..9 vgprs)
    flags = 0 if wave64 else FLAG_WAVE32
    struct.pack_into("<QQ", payload, record_offset + 0x00, code_offset, len(code_blob))
    struct.pack_into("<I", payload, record_offset + 0x14, flags)
    struct.pack_into("<QQII", payload, record_offset + 0x28, layout_offset, used_offset, len(layout), len(used))
    struct.pack_into("<I", payload, record_offset + 0x50, vgprs & 0x3FF)

    # Stage data immediately after record
    payload[record_offset + record_size : record_offset + record_size + len(stage_data)] = stage_data
    payload[layout_offset : layout_offset + len(layout_blob)] = layout_blob
    payload[used_offset : used_offset + len(used_blob)] = used_blob
    payload[code_offset : code_offset + len(code_blob)] = code_blob

    return b"FSSM" + struct.pack("<IQ", 0x101, len(payload)) + bytes(payload)


def build_osg1(name: bytes, system_value: int, comp_type: int = 3, row: int = 0, mask: int = 0xF) -> bytes:
    """Build a DXBC OSG1 output signature part (matches larp-shader/src/emit/container.rs)."""
    name_offset = 8 + 32
    header = struct.pack("<II", 1, 8)
    # stream, name_offset, index, system_value, comp_type, register, mask, rw, pad, pad, min_prec
    row_bytes = struct.pack(
        "<IIIIIIBBBB I",
        0,
        name_offset,
        0,
        system_value,
        comp_type,
        row,
        mask,
        (~mask) & 0xF,
        0,
        0,
        0,
    )
    return header + row_bytes + name + b"\x00"


def build_xbox_dxbc(fssm: bytes, extra_parts: list[tuple[bytes, bytes]] | None = None) -> bytes:
    compressed = zlib.compress(fssm, level=6)
    # XBCH v3 header: magic[4], version u32 (3), packed_size u64, unpacked_size u64
    xbch = b"XBCH" + struct.pack("<IQQ", 3, len(compressed), len(fssm)) + compressed

    # DXIL part data:
    # +0x00..0x18: 24-byte program header placeholder (stripped bitcode / console layout)
    # +0x18: "XDAT", entry_count u32 (1), header_size u32 (0x24), entry[0]: kind=0x0d, offset, size
    xdat_offset = 0x18
    blob_offset = xdat_offset + 12 + 12  # 0x30
    dxil_part = bytearray(blob_offset)
    dxil_part[xdat_offset : xdat_offset + 4] = b"XDAT"
    struct.pack_into("<II", dxil_part, xdat_offset + 4, 1, 0x24)
    struct.pack_into("<III", dxil_part, xdat_offset + 12, 0x0D, blob_offset, len(xbch))
    dxil_part.extend(xbch)

    # Wrap in DXBC container with optional signature parts (OSG1, etc.) + DXIL part
    parts: list[tuple[bytes, bytes]] = list(extra_parts or [])
    parts.append((b"DXIL", bytes(dxil_part)))
    header_size = 0x20 + 4 * len(parts)
    offsets = []
    body = bytearray()
    for fourcc, data in parts:
        offsets.append(header_size + len(body))
        body.extend(fourcc)
        body.extend(struct.pack("<I", len(data)))
        body.extend(data)

    total_size = header_size + len(body)
    # Compute a deterministic 16-byte digest placeholder (VODKA hashes containers with blake3)
    digest = hashlib.md5(bytes(body)).digest()
    header = bytearray(b"DXBC")
    header.extend(digest)
    header.extend(struct.pack("<HHII", 1, 0, total_size, len(parts)))
    for off in offsets:
        header.extend(struct.pack("<I", off))
    return bytes(header) + bytes(body)


def make_cs_stage_data(lds_bytes: int, threads=(64, 1, 1), user_sgprs: int = 5) -> bytes:
    # CS stage data: E+0x24 u32 rsrc2, E+0x28 u32[3] threads
    data = bytearray(0x34)
    lds_granules = (lds_bytes + 511) // 512
    rsrc2 = (user_sgprs << 1) | (lds_granules << 15)
    struct.pack_into("<IIII", data, 0x24, rsrc2, threads[0], threads[1], threads[2])
    return bytes(data)


def make_vs_stage_data() -> bytes:
    # VS stage data:
    # E+0x24: 32 inputs * 5B; E+0xc4: u32 input_count (0)
    # E+0xc8: 32 outputs * 6B; E+0x188: u32 output_count (0)
    data = bytearray(0x18C)
    struct.pack_into("<I", data, 0xC4, 0)
    struct.pack_into("<I", data, 0x188, 0)
    return bytes(data)


def make_ps_stage_data(cb_shader_mask: int = 0xF) -> bytes:
    # PS stage data:
    # E+0x24: 32 inputs * 8B; E+0x124: u32 input_count (0)
    # E+0x134: SPI_PS_INPUT_ADDR (0)
    # E+0x138: DB_SHADER_CONTROL (0)
    # E+0x13c: CB_SHADER_MASK
    # E+0x148: u32 export_patch_size (0)
    # E+0x14c: 8 * (4 + 10 * 10 * 4) = 8 * 404 bytes; each patch offset = 0xFFFFFFFF (none)
    patch_bytes = 4 + 10 * 10 * 4
    data = bytearray(0x14C + 8 * patch_bytes)
    struct.pack_into("<I", data, 0x124, 0)
    struct.pack_into("<I", data, 0x134, 0)
    struct.pack_into("<I", data, 0x138, 0)
    struct.pack_into("<I", data, 0x13C, cb_shader_mask)
    struct.pack_into("<I", data, 0x148, 0)
    for mrt in range(8):
        struct.pack_into("<I", data, 0x14C + mrt * patch_bytes, 0xFFFF_FFFF)
    return bytes(data)


def build_cs_lds() -> bytes:
    """Wave64 GFX10 compute shader with UAV store + LDS group memory (from larp-shader buffer_tests)."""
    words = [
        0xBE85_0380,  # s_mov_b32 s5, 0
        0xF408_0202,  # s_load_dwordx4 s[8:11], s[4:5], 0
        125 << 25,
    ]
    for i in range(4):
        words.append(0x7E00_0200 | ((i + 1) << 17) | i)  # v_mov_b32 v(i+1), s(i)
    words.extend([
        0xD765_0005, 126 | (128 << 9),  # v_mbcnt_lo_u32_b32 v5, exec_lo, 0
        0xD766_0005, 127 | (261 << 9),  # v_mbcnt_hi_u32_b32 v5, exec_hi, v5
        0x340C_0A82,                     # v_lshlrev_b32 v6, 2, v5
        0xD834_0000, 0x0000_0506,        # ds_write_b32 v6, v5
        0xD8D8_0000, 0x0900_0006,        # ds_read_b32 v9, v6
        0xBF8C_C07F,                     # s_waitcnt lgkmcnt(0)
        vop1(V_MOV_B32, 0, 256 + 9),     # v_mov_b32 v0, v9
        0xE070_0000, 0x8002_0000,        # buffer_store_dword v0, off, s[8:11], 0
        S_ENDPGM,
    ])
    layout = [
        pack_root_param(ROOT_CONSTANTS, 0, 4, 0, 0, 0),
        pack_root_param(ROOT_TABLE, 0, 1, 0, 4, 1),
    ]
    used = [
        pack_used_resource(RES_UAV, ROOT_TABLE, 0, 0, 0, 4, 4, 1),
    ]
    fssm = build_fssm("cs", True, 16, layout, used, make_cs_stage_data(256), words)
    return build_xbox_dxbc(fssm)


def build_cs_wave64_loop() -> bytes:
    """Wave64 GFX10 compute shader with divergent EXEC loop + LDS atomic."""
    words = [
        0xBE85_0380,  # s_mov_b32 s5, 0
        0xF408_0202,  # s_load_dwordx4 s[8:11], s[4:5], 0
        125 << 25,
    ]
    for i in range(4):
        words.append(0x7E00_0200 | ((i + 1) << 17) | i)
    words.extend([
        0x7E0A_0280,                              # v_mov_b32 v5, 0
        0xBE8E_047E,                              # s_mov_b64 s[14:15], exec
        0xBE8C_047E,                              # s_mov_b64 s[12:13], exec
        0xBF82_0001,                              # s_branch +1
        0x87FE_0C00,                              # s_and_b64 exec, s[0:1], s[12:13]
        0xD8D8_0014, 0x0600_0005,                 # ds_read_b32 v6, v5 offset:20
        0xD880_0040, 0x0700_0005,                 # ds_add_rtn_u32 v7, v5, v0 offset:64
        0xBF8C_C07F,                              # s_waitcnt lgkmcnt(0)
        0x7C00_0000 | (0xC1 << 17) | (7 << 9) | 262,  # v_cmp_lt_u32 vcc, v6, v7
        0xBE80_246A,                              # s_and_saveexec_b64 s[0:1], vcc
        0x8A8C_7E0C,                              # s_andn2_b64 s[12:13], s[12:13], exec
        0xBF85_FFF6,                              # s_cbranch_scc1 head
        0xBEFE_040E,                              # s_mov_b64 exec, s[14:15]
        0xE070_0000, 0x8002_0000,                 # buffer_store_dword v0, off, s[8:11], 0
        S_ENDPGM,
    ])
    layout = [
        pack_root_param(ROOT_CONSTANTS, 0, 4, 0, 0, 0),
        pack_root_param(ROOT_TABLE, 0, 1, 0, 4, 1),
    ]
    used = [
        pack_used_resource(RES_UAV, ROOT_TABLE, 0, 0, 0, 4, 4, 1),
    ]
    fssm = build_fssm("cs", True, 16, layout, used, make_cs_stage_data(68), words)
    return build_xbox_dxbc(fssm)


def build_vs_fullscreen() -> bytes:
    """
    Wave32 GFX10 fullscreen-triangle vertex shader using SV_VertexID (v0),
    clockwise front-facing in D3D12 clip space:
      v0=0 -> (-1.0, -1.0, 0.0, 1.0)
      v0=1 -> (-1.0,  3.0, 0.0, 1.0)
      v0=2 -> ( 3.0, -1.0, 0.0, 1.0)
    """
    words = [
        vop2(V_AND_B32, 1, INLINE_2, 0),          # v1 = v0 & 2
        vop2(V_LSHLREV_B32, 1, INLINE_1, 1),      # v1 = v1 << 1        (0, 0, 4)
        vop1(V_CVT_F32_U32, 1, 256 + 1),          # v1 = (float)v1      (0.0, 0.0, 4.0)
        vop2(V_ADD_F32, 1, INLINE_FM1, 1),        # v1 = -1.0 + v1      (-1.0, -1.0, 3.0)

        vop2(V_AND_B32, 2, INLINE_1, 0),          # v2 = v0 & 1
        vop2(V_LSHLREV_B32, 2, INLINE_2, 2),      # v2 = v2 << 2        (0, 4, 0)
        vop1(V_CVT_F32_U32, 2, 256 + 2),          # v2 = (float)v2      (0.0, 4.0, 0.0)
        vop2(V_ADD_F32, 2, INLINE_FM1, 2),        # v2 = -1.0 + v2      (-1.0, 3.0, -1.0)

        vop1(V_MOV_B32, 3, INLINE_0),             # v3 = 0.0f
        vop1(V_MOV_B32, 4, INLINE_F1),            # v4 = 1.0f
        *exp_inst(12, 1, 2, 3, 4, en=0xF, done=True, vm=False),  # exp pos0, v1, v2, v3, v4 done
        S_ENDPGM,
    ]
    fssm = build_fssm("vs", False, 8, [], [], make_vs_stage_data(), words)
    return build_xbox_dxbc(fssm, extra_parts=[(b"OSG1", build_osg1(b"SV_Position", system_value=1))])


def build_ps_solid() -> bytes:
    """
    Wave32 GFX10 pixel shader reading RGBA float4 color from Root Constants (s0..s3)
    and exporting directly to render target 0 (mrt0).
    """
    words = [
        vop1(V_MOV_B32, 0, 0),                    # v0 = s0 (R)
        vop1(V_MOV_B32, 1, 1),                    # v1 = s1 (G)
        vop1(V_MOV_B32, 2, 2),                    # v2 = s2 (B)
        vop1(V_MOV_B32, 3, 3),                    # v3 = s3 (A)
        *exp_inst(0, 0, 1, 2, 3, en=0xF, done=True, vm=True),  # exp mrt0, v0, v1, v2, v3 done vm
        S_ENDPGM,
    ]
    layout = [
        pack_root_param(ROOT_CONSTANTS, 0, 4, 0, 0, 0),
    ]
    fssm = build_fssm("ps", False, 8, layout, [], make_ps_stage_data(0xF), words)
    return build_xbox_dxbc(fssm, extra_parts=[(b"OSG1", build_osg1(b"SV_Target", system_value=64))])


def build_cs_wave32_uav() -> bytes:
    """
    Wave32 GFX10 compute shader without wave-size-locked instructions:
    loads UAV descriptor from descriptor table s4, adds root constant s0 to
    thread ID v0, and stores the result via buffer_store_dword. Compiles a
    real host D3D12 Compute PSO even on 8-lane software Vulkan (lavapipe).
    """
    words = [
        0xBE85_0380,                     # s_mov_b32 s5, 0
        0xF408_0202, 125 << 25,          # s_load_dwordx4 s[8:11], s[4:5], null
        0xBF8C_C07F,                     # s_waitcnt lgkmcnt(0)
        0x4A00_0000,                     # v_add_nc_u32 v0, s0, v0
        0xE070_0000, 0x8002_0000,        # buffer_store_dword v0, off, s[8:11], 0
        S_ENDPGM,
    ]
    layout = [
        pack_root_param(ROOT_CONSTANTS, 0, 4, 0, 0, 0),
        pack_root_param(ROOT_TABLE, 0, 1, 0, 4, 1),
    ]
    used = [
        pack_used_resource(RES_UAV, ROOT_TABLE, 0, 0, 0, 4, 4, 1),
    ]
    fssm = build_fssm("cs", False, 8, layout, used, make_cs_stage_data(0, threads=(8, 1, 1)), words)
    return build_xbox_dxbc(fssm)


def main() -> None:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <out-dir>", file=sys.stderr)
        sys.exit(2)
    out_dir = sys.argv[1]
    os.makedirs(out_dir, exist_ok=True)
    shaders = {
        "xbox_cs_lds.dxbc": build_cs_lds(),
        "xbox_cs_wave64_loop.dxbc": build_cs_wave64_loop(),
        "xbox_cs_wave32_uav.dxbc": build_cs_wave32_uav(),
        "xbox_vs_fullscreen.dxbc": build_vs_fullscreen(),
        "xbox_ps_solid.dxbc": build_ps_solid(),
    }
    for name, data in shaders.items():
        path = os.path.join(out_dir, name)
        with open(path, "wb") as f:
            f.write(data)
        print(f"wrote {path} ({len(data)} bytes)")


if __name__ == "__main__":
    main()
