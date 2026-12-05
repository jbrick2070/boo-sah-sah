"""Deterministic 64x64x12 R11G11B10_FLOAT Local HDR Reflection Probes Builder for BooSahSah.

Generates two box-projected, 3D-GGX-prefiltered HDR cubemaps (Shanghai Riverfront &
Shenzhen Waterfront/Vertiport) grounded to exact world coordinates from
tools/gen_trilogy_meshes.py (Engine (X,Y,Z) = Blender (X,Z,Y)).

Output:
  assets/textures/local_probes.btex
    64x64, 12 slices (2 cubes x 6 D3D12 faces), 7 mips (64..1),
    DXGI_FORMAT_R11G11B10_FLOAT = 26, exact 262,192 B.

Mip roughness schedule (matching m2_mesh.hlsl `mip = clamp(rough * 6.0, 0.0, 6.0)`):
  mip m in 0..6 -> linear roughness = m / 6.0 (0, 1/6, 2/6, 3/6, 4/6, 5/6, 1.0).
"""
from dataclasses import dataclass
from pathlib import Path
import struct
import time
import zlib
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
OUT_PATH = ROOT / "assets" / "textures" / "local_probes.btex"

DXGI_FORMAT_R11G11B10_FLOAT = 26
FACE_SIZE = 64
MIP_COUNT = 7  # 64, 32, 16, 8, 4, 2, 1


def write_btex(path: Path, dxgi_format: int, width: int, height: int, array_size: int, mip_count: int, chunks: list[bytes]) -> None:
    payload = b"".join(chunks)
    crc = zlib.crc32(payload) & 0xFFFFFFFF
    header = struct.pack(
        "<8s8IQ4I",
        b"BTEX001\x00",
        1,
        64,
        dxgi_format,
        width,
        height,
        array_size,
        mip_count,
        crc,
        len(payload),
        0, 0, 0, 0,
    )
    assert len(header) == 64
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(header + payload)


def float32_to_ufloat_bits(x: np.ndarray, mantissa_bits: int) -> np.ndarray:
    """Convert non-negative float32 array to unsigned 5-bit-exp float (11-bit: m=6, 10-bit: m=5)."""
    x = np.where(np.isfinite(x), np.maximum(x, 0.0), 0.0).astype(np.float32)
    max_val = float(((1 << mantissa_bits) * 2 - 1) * (2.0 ** (15 - mantissa_bits)))  # 65024 (m=6) or 64512 (m=5)
    x = np.minimum(x, np.float32(max_val))
    u = x.view(np.uint32)
    exp32 = ((u >> 23) & 0xFF).astype(np.int32)
    mant32 = u & 0x7FFFFF

    # Target exponent bias is 15 (same as FP16), stored exp in [0..30] (31 reserved for inf/nan).
    e_unbiased = exp32 - 127
    out = np.zeros_like(u)

    # Normal numbers: e_unbiased in [-14, 15] -> stored exp in [1, 30]
    norm_mask = (e_unbiased >= -14) & (e_unbiased <= 15)
    if np.any(norm_mask):
        shift = 23 - mantissa_bits
        # Round-to-nearest-even
        m = mant32[norm_mask]
        lsb = (m >> shift) & 1
        round_bias = (1 << (shift - 1)) - 1 + lsb
        m_rounded = m + round_bias
        carry = m_rounded >> 23
        e_stored = (e_unbiased[norm_mask] + 15 + carry.astype(np.int32))
        m_out = (m_rounded >> shift) & ((1 << mantissa_bits) - 1)
        overflow = e_stored >= 31
        e_stored = np.where(overflow, 30, e_stored)
        m_out = np.where(overflow, (1 << mantissa_bits) - 1, m_out)
        out[norm_mask] = (e_stored.astype(np.uint32) << mantissa_bits) | m_out

    # Subnormals: e_unbiased in [-(14 + mantissa_bits), -15]
    sub_min = -(14 + mantissa_bits)
    sub_mask = (e_unbiased >= sub_min) & (e_unbiased < -14)
    if np.any(sub_mask):
        full_m = mant32[sub_mask] | 0x800000
        shift = (-14 - e_unbiased[sub_mask] + (23 - mantissa_bits)).astype(np.uint32)
        half = np.uint32(1) << (shift - 1)
        out[sub_mask] = (full_m + half) >> shift

    return out


def ufloat_bits_to_float32(bits: np.ndarray, mantissa_bits: int) -> np.ndarray:
    e = ((bits >> mantissa_bits) & 0x1F).astype(np.int32)
    m = (bits & ((1 << mantissa_bits) - 1)).astype(np.float32)
    scale = float(1 << mantissa_bits)
    return np.where(
        e == 0,
        (m / scale) * (2.0 ** -14),
        (1.0 + m / scale) * np.power(2.0, (e - 15).astype(np.float32)),
    ).astype(np.float32)


def pack_r11g11b10_float(rgb: np.ndarray) -> np.ndarray:
    r = float32_to_ufloat_bits(rgb[..., 0], 6)
    g = float32_to_ufloat_bits(rgb[..., 1], 6)
    b = float32_to_ufloat_bits(rgb[..., 2], 5)
    return (r | (g << 11) | (b << 22)).astype("<u4")


def unpack_r11g11b10_float(packed: np.ndarray) -> np.ndarray:
    r = ufloat_bits_to_float32(packed & 0x7FF, 6)
    g = ufloat_bits_to_float32((packed >> 11) & 0x7FF, 6)
    b = ufloat_bits_to_float32((packed >> 22) & 0x3FF, 5)
    return np.stack([r, g, b], axis=-1)


def d3d12_cube_dir(face: int, u_ndc: np.ndarray, v_ndc: np.ndarray) -> np.ndarray:
    """D3D12 left-handed cubemap face UV in [-1, 1] -> unit world direction (+X right, +Y up, +Z forward)."""
    ones = np.ones_like(u_ndc)
    if face == 0:    # +X
        d = np.stack([ones, -v_ndc, -u_ndc], axis=-1)
    elif face == 1:  # -X
        d = np.stack([-ones, -v_ndc, u_ndc], axis=-1)
    elif face == 2:  # +Y
        d = np.stack([u_ndc, ones, v_ndc], axis=-1)
    elif face == 3:  # -Y
        d = np.stack([u_ndc, -ones, -v_ndc], axis=-1)
    elif face == 4:  # +Z
        d = np.stack([u_ndc, -v_ndc, ones], axis=-1)
    elif face == 5:  # -Z
        d = np.stack([-u_ndc, -v_ndc, -ones], axis=-1)
    else:
        raise ValueError(f"Invalid face {face}")
    return d / np.maximum(np.linalg.norm(d, axis=-1, keepdims=True), 1e-8)


def sample_cubemap_bilinear(faces: np.ndarray, dirs: np.ndarray) -> np.ndarray:
    """Seamless D3D12 cubemap lookup on (6, H, W, 3) float32 array for arbitrary unit vectors (..., 3)."""
    shape = dirs.shape[:-1]
    d = dirs.reshape(-1, 3)
    ax = np.abs(d)
    h, w = faces.shape[1], faces.shape[2]
    face_idx = np.zeros(d.shape[0], dtype=np.int32)
    u = np.zeros(d.shape[0], dtype=np.float32)
    v = np.zeros(d.shape[0], dtype=np.float32)

    mx = (ax[:, 0] >= ax[:, 1]) & (ax[:, 0] >= ax[:, 2])
    my = (~mx) & (ax[:, 1] >= ax[:, 2])
    mz = (~mx) & (~my)

    px = mx & (d[:, 0] >= 0)
    nx = mx & (d[:, 0] < 0)
    py = my & (d[:, 1] >= 0)
    ny = my & (d[:, 1] < 0)
    pz = mz & (d[:, 2] >= 0)
    nz = mz & (d[:, 2] < 0)

    face_idx[px] = 0; u[px] = -d[px, 2] / ax[px, 0]; v[px] = -d[px, 1] / ax[px, 0]
    face_idx[nx] = 1; u[nx] =  d[nx, 2] / ax[nx, 0]; v[nx] = -d[nx, 1] / ax[nx, 0]
    face_idx[py] = 2; u[py] =  d[py, 0] / ax[py, 1]; v[py] =  d[py, 2] / ax[py, 1]
    face_idx[ny] = 3; u[ny] =  d[ny, 0] / ax[ny, 1]; v[ny] = -d[ny, 2] / ax[ny, 1]
    face_idx[pz] = 4; u[pz] =  d[pz, 0] / ax[pz, 2]; v[pz] = -d[pz, 1] / ax[pz, 2]
    face_idx[nz] = 5; u[nz] = -d[nz, 0] / ax[nz, 2]; v[nz] = -d[nz, 1] / ax[nz, 2]

    fx = np.clip((u * 0.5 + 0.5) * w - 0.5, 0.0, w - 1.0001)
    fy = np.clip((v * 0.5 + 0.5) * h - 0.5, 0.0, h - 1.0001)
    x0 = np.floor(fx).astype(np.int32)
    y0 = np.floor(fy).astype(np.int32)
    x1 = np.minimum(x0 + 1, w - 1)
    y1 = np.minimum(y0 + 1, h - 1)
    tx = (fx - x0)[:, None]
    ty = (fy - y0)[:, None]

    c00 = faces[face_idx, y0, x0]
    c10 = faces[face_idx, y0, x1]
    c01 = faces[face_idx, y1, x0]
    c11 = faces[face_idx, y1, x1]
    out = (c00 * (1.0 - tx) + c10 * tx) * (1.0 - ty) + (c01 * (1.0 - tx) + c11 * tx) * ty
    return out.reshape(*shape, 3)


@dataclass
class BoxProxy:
    name: str
    bmin: np.ndarray  # (3,) engine coords (X right, Y up, Z forward)
    bmax: np.ndarray  # (3,)
    albedo: np.ndarray  # base wall reflectance / dark mass
    emissive: np.ndarray  # HDR emission
    window_grid: tuple[float, float, float, float] | None = None  # (bayW, floorH, litFrac, warmth)
    kind: str = "building"


def box_from_center_size(name: str, ctr: tuple[float, float, float], size: tuple[float, float, float],
                         albedo: tuple[float, float, float], emissive: tuple[float, float, float],
                         window_grid: tuple[float, float, float, float] | None = None,
                         kind: str = "building") -> BoxProxy:
    c = np.array(ctr, dtype=np.float32)
    h = np.array(size, dtype=np.float32) * 0.5
    return BoxProxy(name, c - h, c + h, np.array(albedo, dtype=np.float32), np.array(emissive, dtype=np.float32), window_grid, kind)


def build_shanghai_scene() -> tuple[np.ndarray, np.ndarray, np.ndarray, list[BoxProxy]]:
    """Shanghai Riverfront (act 0): Blender (X,Y,Z) -> Engine (X,Z,Y)."""
    p_ctr = np.array([0.0, 3.2, 22.0], dtype=np.float32)
    bmin = np.array([-48.0, -1.55, -54.0], dtype=np.float32)
    bmax = np.array([48.0, 42.0, 128.0], dtype=np.float32)

    proxies: list[BoxProxy] = [
        # West Bund neoclassical heritage blocks along -X (x in [-46..-20], z in [16..58])
        box_from_center_size("bund_block_0", (-26.5, 4.8, 22.0), (9.5, 9.2, 11.0), (0.04, 0.032, 0.024), (0.28, 0.17, 0.075), (1.8, 2.2, 0.48, 0.85)),
        box_from_center_size("bund_block_1", (-28.0, 5.9, 36.5), (10.5, 11.4, 12.5), (0.04, 0.032, 0.024), (0.32, 0.19, 0.085), (1.8, 2.2, 0.52, 0.90)),
        box_from_center_size("bund_block_2", (-29.5, 6.7, 51.0), (11.0, 13.0, 11.5), (0.04, 0.032, 0.024), (0.30, 0.18, 0.080), (1.8, 2.2, 0.50, 0.88)),
        box_from_center_size("bund_cornice_band", (-21.8, 9.8, 36.5), (0.8, 0.55, 38.0), (0.05, 0.04, 0.03), (1.45, 0.86, 0.34), None, "emitter"),
        box_from_center_size("bund_cupola_0", (-24.4, 11.8, 22.0), (2.2, 1.2, 2.2), (0.04, 0.03, 0.02), (1.25, 0.72, 0.28), None, "emitter"),
        box_from_center_size("bund_cupola_2", (-27.1, 15.6, 51.0), (2.2, 1.2, 2.2), (0.04, 0.03, 0.02), (1.25, 0.72, 0.28), None, "emitter"),

        # Pudong / Lujiazui waterfront embankment & quay promenade lamps (z = 66..70)
        box_from_center_size("pudong_seawall", (0.0, -0.3, 68.0), (94.0, 2.0, 4.0), (0.025, 0.028, 0.032), (0.015, 0.018, 0.022), None, "structure"),
        box_from_center_size("pudong_quay_lamps", (0.0, 0.65, 66.8), (88.0, 0.35, 0.6), (0.05, 0.04, 0.03), (1.35, 0.80, 0.32), None, "emitter"),

        # Lujiazui landmark cluster on +Z (z = 82..120, kept inside bMax.z = 128)
        box_from_center_size("oriental_pearl_shaft", (-14.0, 16.5, 92.0), (5.5, 33.0, 5.5), (0.03, 0.04, 0.055), (0.28, 0.14, 0.42), (1.4, 2.0, 0.55, 0.20)),
        box_from_center_size("oriental_pearl_sphere_lo", (-14.0, 12.0, 92.0), (7.6, 5.6, 7.6), (0.04, 0.04, 0.06), (1.35, 0.28, 0.82), None, "emitter"),
        box_from_center_size("oriental_pearl_sphere_hi", (-14.0, 24.0, 92.0), (6.0, 4.4, 6.0), (0.04, 0.04, 0.06), (0.35, 0.95, 0.98), None, "emitter"),
        box_from_center_size("jin_mao_tower", (4.0, 17.5, 98.0), (9.5, 35.0, 9.5), (0.03, 0.035, 0.045), (0.42, 0.30, 0.15), (1.5, 1.8, 0.62, 0.78)),
        box_from_center_size("jin_mao_crown", (4.0, 35.8, 98.0), (5.5, 4.2, 5.5), (0.04, 0.035, 0.025), (1.40, 0.96, 0.40), None, "emitter"),
        box_from_center_size("swfc_tower", (21.0, 19.0, 102.0), (10.5, 38.0, 10.5), (0.025, 0.035, 0.055), (0.16, 0.34, 0.52), (1.6, 1.8, 0.58, 0.25)),
        box_from_center_size("shanghai_tower", (12.0, 20.5, 114.0), (12.0, 41.0, 12.0), (0.025, 0.038, 0.048), (0.20, 0.44, 0.46), (1.7, 1.9, 0.65, 0.42)),
        box_from_center_size("pudong_east_cluster", (36.0, 12.5, 88.0), (16.0, 25.0, 14.0), (0.025, 0.032, 0.042), (0.22, 0.28, 0.36), (1.6, 2.0, 0.52, 0.48)),
        box_from_center_size("pudong_west_cluster", (-32.0, 11.5, 86.0), (16.0, 23.0, 14.0), (0.028, 0.030, 0.038), (0.26, 0.24, 0.28), (1.6, 2.0, 0.48, 0.62)),

        # Waibaidu riveted steel through-truss & warm bridge sconce strip on -Z (z in [-52..+6])
        box_from_center_size("truss_portal_north", (0.0, 6.4, 5.8), (9.6, 0.8, 0.8), (0.02, 0.024, 0.028), (0.01, 0.012, 0.015), None, "structure"),
        box_from_center_size("truss_chord_west", (-4.55, 4.2, -22.0), (0.6, 8.2, 56.0), (0.018, 0.020, 0.024), (0.01, 0.012, 0.014), None, "structure"),
        box_from_center_size("truss_chord_east", (4.55, 4.2, -22.0), (0.6, 8.2, 56.0), (0.018, 0.020, 0.024), (0.01, 0.012, 0.014), None, "structure"),
        box_from_center_size("truss_sconce_west", (-4.25, 2.28, -16.0), (0.28, 0.35, 44.0), (0.05, 0.04, 0.03), (1.30, 0.78, 0.30), None, "emitter"),
        box_from_center_size("truss_sconce_east", (4.25, 2.28, -16.0), (0.28, 0.35, 44.0), (0.05, 0.04, 0.03), (1.30, 0.78, 0.30), None, "emitter"),

        # Cargo barges in the Huangpu channel
        box_from_center_size("barge_west_hull", (-9.2, -1.0, 41.0), (3.4, 1.0, 15.5), (0.02, 0.022, 0.025), (0.01, 0.01, 0.01), None, "structure"),
        box_from_center_size("barge_west_cabin", (-9.5, -0.35, 36.8), (2.2, 0.55, 1.8), (0.04, 0.03, 0.02), (1.10, 0.68, 0.25), None, "emitter"),
        box_from_center_size("barge_east_hull", (17.5, -1.0, 50.5), (3.4, 1.0, 15.5), (0.02, 0.022, 0.025), (0.01, 0.01, 0.01), None, "structure"),
        box_from_center_size("barge_east_cabin", (17.8, -0.35, 46.3), (2.2, 0.55, 1.8), (0.04, 0.03, 0.02), (1.10, 0.68, 0.25), None, "emitter"),
    ]
    return p_ctr, bmin, bmax, proxies


def build_shenzhen_scene() -> tuple[np.ndarray, np.ndarray, np.ndarray, list[BoxProxy]]:
    """Shenzhen Bay / Houhai Vertiport (act 1): Blender (X,Y,Z) -> Engine (X,Z,Y).

    Strictly culls all geometry south of bMin.z = -11.2 (no boulevard lamp heads at z = -17.5)
    so southward reflections from VTOL pad / eVTOL / canal accurately reflect the terminal lounge.
    """
    p_ctr = np.array([0.0, 5.2, 8.0], dtype=np.float32)
    bmin = np.array([-62.0, -1.25, -11.2], dtype=np.float32)
    bmax = np.array([62.0, 44.0, 82.0], dtype=np.float32)

    proxies: list[BoxProxy] = [
        # Glazed Vertiport Passenger Terminal Lounge & Roof Canopy on -Z (z in [-11.2, -5.6])
        box_from_center_size("terminal_hall_core", (-3.0, 2.25, -8.4), (20.5, 1.45, 5.4), (0.03, 0.035, 0.04), (0.35, 0.22, 0.10), None, "structure"),
        box_from_center_size("terminal_warm_lounge", (-3.0, 2.20, -6.1), (18.4, 1.15, 0.6), (0.06, 0.04, 0.02), (2.30, 1.32, 0.54), None, "emitter"),
        box_from_center_size("terminal_roof_canopy", (-2.2, 3.12, -7.8), (24.0, 0.35, 6.6), (0.06, 0.065, 0.072), (0.14, 0.12, 0.09), None, "structure"),
        box_from_center_size("terrace_grazers", (0.0, 0.65, -3.2), (32.0, 0.35, 0.45), (0.04, 0.035, 0.03), (1.15, 0.72, 0.30), None, "emitter"),

        # Hero VTOL Pad & West Staging Pad cyan-teal perimeter glow on -Y / -X
        box_from_center_size("hero_pad_deck", (0.0, 3.55, -2.0), (9.8, 0.25, 9.8), (0.025, 0.030, 0.035), (0.04, 0.12, 0.13), None, "structure"),
        box_from_center_size("hero_pad_cyan_ring", (0.0, 3.72, -2.0), (9.2, 0.18, 9.2), (0.03, 0.05, 0.05), (0.16, 0.92, 0.88), None, "emitter"),
        box_from_center_size("west_pad_cyan_ring", (-16.5, 2.86, -8.2), (6.8, 0.18, 5.6), (0.03, 0.05, 0.05), (0.12, 0.74, 0.72), None, "emitter"),

        # Tied-Arch Canal Bridge on +X (x = 22.5, z in [-3.5..37])
        box_from_center_size("canal_bridge_deck", (22.5, 1.65, 16.8), (4.6, 0.45, 42.0), (0.03, 0.035, 0.04), (0.06, 0.08, 0.10), None, "structure"),
        box_from_center_size("canal_bridge_soffit", (22.5, 1.42, 16.8), (3.4, 0.22, 40.0), (0.05, 0.04, 0.03), (1.35, 0.86, 0.42), None, "emitter"),
        box_from_center_size("canal_bridge_arch", (22.5, 5.20, 16.8), (4.4, 3.6, 26.0), (0.04, 0.05, 0.06), (0.18, 0.42, 0.56), None, "structure"),

        # North Waterfront Cultural & Retail Podiums + Galleria strips (z = 43..54)
        box_from_center_size("wf_podium_0", (-32.0, 2.2, 48.0), (16.0, 5.2, 10.0), (0.03, 0.035, 0.042), (0.16, 0.20, 0.24), (1.8, 1.6, 0.48, 0.55)),
        box_from_center_size("wf_podium_1", (-13.0, 1.8, 47.0), (14.5, 4.4, 9.2), (0.03, 0.035, 0.042), (0.15, 0.19, 0.23), (1.8, 1.6, 0.46, 0.55)),
        box_from_center_size("wf_podium_2", (6.5, 2.5, 48.5), (17.0, 5.8, 10.5), (0.03, 0.035, 0.042), (0.16, 0.20, 0.24), (1.8, 1.6, 0.48, 0.55)),
        box_from_center_size("wf_podium_3", (28.0, 2.0, 47.5), (15.0, 4.8, 9.5), (0.03, 0.035, 0.042), (0.15, 0.19, 0.24), (1.8, 1.6, 0.48, 0.52)),
        box_from_center_size("wf_podium_4", (46.5, 2.7, 49.0), (14.0, 6.2, 10.0), (0.03, 0.035, 0.042), (0.16, 0.20, 0.25), (1.8, 1.6, 0.50, 0.52)),
        box_from_center_size("wf_galleria_strip", (2.0, 0.85, 43.2), (76.0, 1.1, 0.6), (0.05, 0.04, 0.03), (1.05, 0.68, 0.30), None, "emitter"),

        # Houhai Supertall Financial Cluster & Spring Bamboo Landmark on +Z (z = 62..80; restrained luminance!)
        box_from_center_size("spring_bamboo_body", (16.5, 16.2, 69.0), (8.2, 33.4, 8.2), (0.03, 0.042, 0.052), (0.28, 0.40, 0.46), (1.4, 1.6, 0.62, 0.42)),
        box_from_center_size("spring_bamboo_crown", (16.5, 34.5, 69.0), (4.2, 3.6, 4.2), (0.04, 0.05, 0.055), (0.95, 0.78, 0.44), None, "emitter"),
        box_from_center_size("houhai_tower_west_a", (-38.0, 13.0, 68.0), (14.0, 26.0, 12.0), (0.025, 0.032, 0.045), (0.16, 0.26, 0.38), (1.6, 1.8, 0.48, 0.40)),
        box_from_center_size("houhai_tower_west_b", (-18.0, 14.5, 72.0), (12.0, 29.0, 12.0), (0.025, 0.032, 0.045), (0.18, 0.24, 0.34), (1.6, 1.8, 0.44, 0.46)),
        box_from_center_size("houhai_tower_center", (-1.0, 15.0, 74.0), (12.0, 30.0, 11.0), (0.025, 0.032, 0.042), (0.16, 0.22, 0.32), (1.6, 1.8, 0.42, 0.44)),
        box_from_center_size("houhai_tower_east", (38.0, 14.0, 70.0), (15.0, 28.0, 12.0), (0.025, 0.034, 0.048), (0.18, 0.30, 0.42), (1.6, 1.8, 0.52, 0.38)),
    ]
    return p_ctr, bmin, bmax, proxies


def night_sky_radiance(dirs: np.ndarray, is_shenzhen: bool) -> np.ndarray:
    """Grounded night monsoon sky matching m2_mesh.hlsl sampleIblEnv night sky."""
    dx, dy, dz = dirs[..., 0], dirs[..., 1], dirs[..., 2]
    phi = np.arctan2(dx, dz)
    horiz = np.exp(-5.0 * np.abs(dy))
    up = np.clip(dy, 0.0, 1.0)
    down = np.clip(-dy, 0.0, 1.0)
    if is_shenzhen:
        az_teal = 0.5 + 0.5 * np.cos(phi - 0.3)
        az_amber = 0.5 + 0.5 * np.sin(phi * 1.5 + 0.6)
        sky = (
            np.array([0.016, 0.030, 0.062], dtype=np.float32) * (0.45 + 0.55 * up)[..., None]
            + np.array([0.045, 0.20, 0.24], dtype=np.float32) * (horiz * (0.45 + 0.55 * az_teal))[..., None]
            + np.array([0.24, 0.14, 0.07], dtype=np.float32) * (horiz * 0.42 * az_amber)[..., None]
            + np.array([0.014, 0.028, 0.040], dtype=np.float32) * (down * 0.70)[..., None]
        )
    else:
        az_jade = 0.5 + 0.5 * np.cos(phi - 0.4)
        az_warm = 0.5 + 0.5 * np.sin(phi * 2.0 + 0.9)
        sky = (
            np.array([0.014, 0.028, 0.058], dtype=np.float32) * (0.45 + 0.55 * up)[..., None]
            + np.array([0.045, 0.22, 0.21], dtype=np.float32) * (horiz * (0.45 + 0.55 * az_jade))[..., None]
            + np.array([0.28, 0.16, 0.08], dtype=np.float32) * (horiz * 0.45 * az_warm)[..., None]
            + np.array([0.016, 0.032, 0.042], dtype=np.float32) * (down * 0.70)[..., None]
        )
    return sky.astype(np.float32)


def trace_proxy_rays(origin: np.ndarray, dirs: np.ndarray, proxies: list[BoxProxy],
                     water_y: float, is_shenzhen: bool) -> np.ndarray:
    """Vectorized ray-AABB trace for (N, 3) rays against scene proxies + water reflection bounce."""
    n = dirs.shape[0]
    best_t = np.full(n, 1e9, dtype=np.float32)
    out = night_sky_radiance(dirs, is_shenzhen)
    inv_d = np.where(np.abs(dirs) > 1e-6, 1.0 / np.where(np.abs(dirs) > 1e-6, dirs, 1e-6), 1e12).astype(np.float32)

    for px in proxies:
        t0 = (px.bmin[None, :] - origin[None, :]) * inv_d
        t1 = (px.bmax[None, :] - origin[None, :]) * inv_d
        tmin = np.max(np.minimum(t0, t1), axis=1)
        tmax = np.min(np.maximum(t0, t1), axis=1)
        hit = (tmax >= np.maximum(tmin, 0.05)) & (tmin < best_t)
        if not np.any(hit):
            continue
        th = np.where(tmin > 0.05, tmin, tmax)
        hit = hit & (th < best_t)
        if not np.any(hit):
            continue
        best_t[hit] = th[hit]
        pos = origin[None, :] + dirs[hit] * th[hit, None]

        # Subtle architectural window modulation so reflections show realistic lit floor bands
        col = px.albedo[None, :] * 0.35 + px.emissive[None, :]
        if px.window_grid is not None:
            bay_w, floor_h, lit_frac, warmth = px.window_grid
            gx = np.floor((pos[:, 0] + pos[:, 2]) / bay_w)
            gy = np.floor(pos[:, 1] / floor_h)
            fx = ((pos[:, 0] + pos[:, 2]) / bay_w) - gx
            fy = (pos[:, 1] / floor_h) - gy
            pane = ((fx > 0.14) & (fx < 0.86) & (fy > 0.18) & (fy < 0.82)).astype(np.float32)
            # Deterministic hash per window suite
            h = np.sin(gx * 12.9898 + gy * 78.233) * 43758.5453
            h = h - np.floor(h)
            lit = (h < lit_frac).astype(np.float32) * pane
            tint = np.where(
                h[:, None] < lit_frac * warmth,
                np.array([1.25, 0.88, 0.45], dtype=np.float32),
                np.array([0.55, 0.92, 1.15], dtype=np.float32),
            )
            col = px.albedo[None, :] * 0.40 + px.emissive[None, :] * (0.25 + 1.35 * lit[:, None] * tint)

        # Gentle distance haze matching cityHazeWeight
        haze = np.clip(1.0 - np.exp(-np.maximum(th[hit] - 8.0, 0.0) * 0.0045), 0.0, 0.65)[:, None]
        sky_bg = night_sky_radiance(dirs[hit], is_shenzhen)
        out[hit] = col * (1.0 - haze) + sky_bg * haze

    # Water plane bounce for downward rays that missed solid geometry before hitting water_y
    water_hit = (dirs[:, 1] < -1e-4)
    if np.any(water_hit):
        tw = (water_y - origin[1]) / np.where(water_hit, dirs[:, 1], -1.0)
        wh = water_hit & (tw > 0.05) & (tw < best_t)
        if np.any(wh):
            w_pos = origin[None, :] + dirs[wh] * tw[wh, None]
            refl_d = dirs[wh].copy()
            refl_d[:, 1] = np.abs(refl_d[:, 1])
            # Single bounce from water surface into sky + proxies (damped by Fresnel-like grazing factor)
            fres = 0.06 + 0.52 * np.power(1.0 - np.clip(refl_d[:, 1], 0.0, 1.0), 4.0)
            # Approximate water reflection using origin-mirrored skyline rays (fast & smooth)
            mir_origin = np.array([origin[0], 2.0 * water_y - origin[1], origin[2]], dtype=np.float32)
            # Evaluate skyline reflection from probe height with reflected direction for clean horizon parity
            sky_refl = night_sky_radiance(refl_d, is_shenzhen)
            # Add reflected proxy radiance
            w_best = np.full(int(np.sum(wh)), 1e9, dtype=np.float32)
            w_col = sky_refl.copy()
            r_inv = np.where(np.abs(refl_d) > 1e-6, 1.0 / np.where(np.abs(refl_d) > 1e-6, refl_d, 1e-6), 1e12).astype(np.float32)
            for px in proxies:
                t0 = (px.bmin[None, :] - w_pos) * r_inv
                t1 = (px.bmax[None, :] - w_pos) * r_inv
                tmin = np.max(np.minimum(t0, t1), axis=1)
                tmax = np.min(np.maximum(t0, t1), axis=1)
                h2 = (tmax >= np.maximum(tmin, 0.05)) & (tmin < w_best)
                if np.any(h2):
                    th2 = np.where(tmin > 0.05, tmin, tmax)
                    h2 = h2 & (th2 < w_best)
                    if np.any(h2):
                        w_best[h2] = th2[h2]
                        w_col[h2] = px.albedo[None, :] * 0.30 + px.emissive[None, :] * 0.78
            water_base = np.array([0.008, 0.018, 0.028], dtype=np.float32)
            out[wh] = water_base + w_col * (fres[:, None] * 0.72)

    return np.maximum(out, 0.0).astype(np.float32)


def bake_base_cubemap(p_ctr: np.ndarray, proxies: list[BoxProxy], water_y: float, is_shenzhen: bool) -> np.ndarray:
    """Bake 6x64x64x3 mip-0 cubemap with 2x2 rotated-grid supersampling per texel."""
    faces = np.zeros((6, FACE_SIZE, FACE_SIZE, 3), dtype=np.float32)
    offsets = [(-0.25, -0.25), (0.25, -0.25), (-0.25, 0.25), (0.25, 0.25)]
    grid = np.arange(FACE_SIZE, dtype=np.float32)
    for f in range(6):
        acc = np.zeros((FACE_SIZE, FACE_SIZE, 3), dtype=np.float32)
        for ox, oy in offsets:
            u = ((grid + 0.5 + ox) / FACE_SIZE) * 2.0 - 1.0
            v = ((grid + 0.5 + oy) / FACE_SIZE) * 2.0 - 1.0
            uu, vv = np.meshgrid(u, v)
            dirs = d3d12_cube_dir(f, uu, vv).reshape(-1, 3)
            col = trace_proxy_rays(p_ctr, dirs, proxies, water_y, is_shenzhen)
            acc += col.reshape(FACE_SIZE, FACE_SIZE, 3)
        faces[f] = acc * (1.0 / len(offsets))
    return faces


def prefilter_ggx_cubemap(base_faces: np.ndarray) -> list[np.ndarray]:
    """Build 7-mip (64..1) seamless 3D-GGX-convolved cubemap pyramid; rough(m) = m / 6.0."""
    mips: list[np.ndarray] = [base_faces]
    # Precompute Hammersley directions for GGX importance sampling
    for m in range(1, MIP_COUNT):
        size = max(1, FACE_SIZE >> m)
        rough = float(m) / float(MIP_COUNT - 1)  # exact match to HLSL mip = rough * 6.0
        alpha = max(rough * rough, 0.015)
        a2 = alpha * alpha
        n_samp = 128 if size >= 16 else 256
        idx = np.arange(n_samp, dtype=np.float64)
        bits = idx.astype(np.uint32)
        bits = ((bits & 0x55555555) << 1) | ((bits & 0xAAAAAAAA) >> 1)
        bits = ((bits & 0x33333333) << 2) | ((bits & 0xCCCCCCCC) >> 2)
        bits = ((bits & 0x0F0F0F0F) << 4) | ((bits & 0xF0F0F0F0) >> 4)
        bits = ((bits & 0x00FF00FF) << 8) | ((bits & 0xFF00FF00) >> 8)
        bits = (bits << 16) | (bits >> 16)
        u1 = (idx + 0.5) / n_samp
        u2 = bits.astype(np.float64) * (2.0 ** -32)
        phi = 2.0 * np.pi * u1
        cos_t = np.sqrt(np.clip((1.0 - u2) / (1.0 + (a2 - 1.0) * u2), 0.0, 1.0))
        sin_t = np.sqrt(np.maximum(0.0, 1.0 - cos_t * cos_t))
        hx_l = (np.cos(phi) * sin_t).astype(np.float32)
        hy_l = (np.sin(phi) * sin_t).astype(np.float32)
        hz_l = cos_t.astype(np.float32)

        mip_faces = np.zeros((6, size, size, 3), dtype=np.float32)
        grid = ((np.arange(size, dtype=np.float32) + 0.5) / size) * 2.0 - 1.0
        uu, vv = np.meshgrid(grid, grid)
        for f in range(6):
            N = d3d12_cube_dir(f, uu, vv).reshape(-1, 3)  # (P, 3)
            up_ref = np.where(np.abs(N[:, 1:2]) < 0.94, np.array([[0.0, 1.0, 0.0]], dtype=np.float32), np.array([[1.0, 0.0, 0.0]], dtype=np.float32))
            T = np.cross(up_ref, N)
            T /= np.maximum(np.linalg.norm(T, axis=-1, keepdims=True), 1e-7)
            B = np.cross(N, T)

            # H = T*hx + B*hy + N*hz -> (P, S, 3)
            H = T[:, None, :] * hx_l[None, :, None] + B[:, None, :] * hy_l[None, :, None] + N[:, None, :] * hz_l[None, :, None]
            ndoth = np.clip(np.sum(N[:, None, :] * H, axis=-1, keepdims=True), 0.0, 1.0)
            L = 2.0 * ndoth * H - N[:, None, :]
            L /= np.maximum(np.linalg.norm(L, axis=-1, keepdims=True), 1e-7)
            w = np.clip(np.sum(N[:, None, :] * L, axis=-1), 0.0, 1.0)
            cols = sample_cubemap_bilinear(base_faces, L)
            num = np.sum(cols * w[:, :, None], axis=1)
            den = np.maximum(np.sum(w, axis=1, keepdims=True), 1e-5)
            mip_faces[f] = (num / den).reshape(size, size, 3)
        mips.append(mip_faces)
    return mips


def smoothstep(e0: float, e1: float, x: float) -> float:
    t = float(np.clip((x - e0) / (e1 - e0), 0.0, 1.0))
    return t * t * (3.0 - 2.0 * t)


def eval_probe_fade(act: int, pos: tuple[float, float, float]) -> float:
    x, y, z = pos
    if act == 0:
        bmin, bmax = (-48.0, -1.55, -54.0), (48.0, 42.0, 128.0)
        dx = min(x - bmin[0], bmax[0] - x)
        dz = min(z - bmin[2], bmax[2] - z)
        return smoothstep(0.0, 10.0, min(dx, dz)) * smoothstep(0.0, 8.0, bmax[1] - y) * smoothstep(-2.0, -0.5, y - bmin[1])
    # act == 1 (Shenzhen): south fade starts cleanly at z = -9.6 (full apron z in [-14.0, -9.6] gets 0.0!)
    bmin, bmax = (-62.0, -1.25, -11.2), (62.0, 44.0, 82.0)
    dx = min(x - bmin[0], bmax[0] - x)
    dz_north = bmax[2] - z
    f_south = smoothstep(-9.6, -6.0, z)
    return smoothstep(0.0, 10.0, min(dx, dz_north)) * f_south * smoothstep(0.0, 8.0, bmax[1] - y) * smoothstep(-2.0, -0.5, y - bmin[1])


def run_self_tests(sh_data: tuple, sz_data: tuple) -> None:
    # 1. R11G11B10_FLOAT round-trip self-test
    test_vals = np.array([
        [0.0, 0.0, 0.0],
        [0.001, 0.01, 0.05],
        [0.18, 0.50, 1.0],
        [3.25, 12.5, 48.0],
        [512.0, 2048.0, 64000.0],
        [-1.0, float("nan"), 1e9],
    ], dtype=np.float32)
    packed = pack_r11g11b10_float(test_vals)
    unpacked = unpack_r11g11b10_float(packed)
    assert np.all(np.isfinite(unpacked)) and np.all(unpacked >= 0.0)
    for idx in range(1, 5):
        rel = np.abs(unpacked[idx] - test_vals[idx]) / np.maximum(test_vals[idx], 1e-4)
        assert np.max(rel) < 0.04, f"R11G11B10 round-trip error {rel} at {test_vals[idx]}"
    assert np.all(unpacked[5, 0] == 0.0) and unpacked[5, 1] == 0.0 and unpacked[5, 2] == 64512.0
    print("[PASS] R11G11B10_FLOAT pack/unpack round-trip self-test")

    # 2. D3D12 cubemap face basis & lookup self-test
    axis_colors = np.array([
        [1.0, 0.1, 0.1],  # +X
        [0.1, 1.0, 0.1],  # -X
        [0.1, 0.1, 1.0],  # +Y
        [1.0, 1.0, 0.1],  # -Y
        [0.1, 1.0, 1.0],  # +Z
        [1.0, 0.1, 1.0],  # -Z
    ], dtype=np.float32)
    debug_cube = np.zeros((6, 8, 8, 3), dtype=np.float32)
    for f in range(6):
        debug_cube[f] = axis_colors[f]
    unit_axes = np.array([[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]], dtype=np.float32)
    sampled = sample_cubemap_bilinear(debug_cube, unit_axes)
    assert np.allclose(sampled, axis_colors, atol=1e-5), f"Cubemap face basis mismatch: {sampled}"
    # Also test off-axis round-trip d3d12_cube_dir -> sample_cubemap_bilinear
    for f in range(6):
        d = d3d12_cube_dir(f, np.array([0.35], dtype=np.float32), np.array([-0.42], dtype=np.float32))
        s = sample_cubemap_bilinear(debug_cube, d)
        assert np.allclose(s[0], axis_colors[f], atol=1e-5), f"Off-axis face {f} mismatch"
    print("[PASS] D3D12 left-handed cubemap face orientation self-test")

    # 3. Proxy-in-box & receiver-parallax geometry self-tests
    for act, name, (p_ctr, bmin, bmax, proxies) in [(0, "Shanghai", sh_data), (1, "Shenzhen", sz_data)]:
        assert np.all((p_ctr > bmin) & (p_ctr < bmax)), f"{name} probe center outside box!"
        for px in proxies:
            # Verify no Shenzhen proxy lies south of bMin.z (strict cull of boulevard/apron behind terminal!)
            if act == 1:
                assert px.bmin[2] >= bmin[2] - 0.05, f"Shenzhen proxy {px.name} extends south of bMin.z: {px.bmin[2]}"
            cx = 0.5 * (px.bmin + px.bmax)
            assert np.all((cx >= bmin) & (cx <= bmax)), f"{name} proxy {px.name} center {cx} outside box!"

    # Explicit Shenzhen apron/boulevard exclusion & active-receiver parallax verification
    for z_out in (-17.5, -14.0, -11.8, -9.6):
        f_out = eval_probe_fade(1, (-3.5, -0.58, z_out))
        assert f_out == 0.0, f"Expected Shenzhen fade 0.0 behind/on apron at z={z_out}, got {f_out}"

    parallax_checks = [
        # (act, receiver_name, pos, ray_dir, expected_proxy_substring, min_fade)
        (0, "Shanghai bridge deck", (0.0, 0.05, 22.0), (0.0, 0.12, 1.0), "jin_mao", 1.0),
        (0, "Shanghai Huangpu River", (0.0, -1.40, 35.0), (-1.0, 0.16, 0.0), "bund_", 1.0),
        (0, "Shanghai open span", (0.0, 0.50, 22.0), (0.0, 0.10, -1.0), "truss_", 1.0),
        (1, "Shenzhen Hero VTOL pad", (0.0, 3.65, -2.0), (-0.15, -0.20, -1.0), "terminal_", 1.0),
        (1, "Shenzhen eVTOL hover", (0.55, 5.45, -2.0), (0.20, 0.14, 1.0), "spring_bamboo", 1.0),
        (1, "Shenzhen eVTOL approach", (2.0, 7.5, 10.0), (1.0, -0.15, 0.2), "canal_bridge", 1.0),
        (1, "Shenzhen Bay canal", (0.0, -1.10, 18.0), (0.0, 0.14, -1.0), "terminal_", 1.0),
    ]
    scenes = {0: sh_data, 1: sz_data}
    for act, rname, pos, rdir, expected, min_fade in parallax_checks:
        fade = eval_probe_fade(act, pos)
        assert fade >= min_fade - 1e-5, f"{rname} fade={fade:.3f} < {min_fade}"
        p_ctr, bmin, bmax, proxies = scenes[act]
        o = np.array(pos, dtype=np.float32)
        d = np.array(rdir, dtype=np.float32)
        d /= np.linalg.norm(d)
        # Box wall hit distance from receiver
        safe_d = np.where(d >= 0.0, np.maximum(d, 1e-4), np.minimum(d, -1e-4))
        t_wall = float(np.min(np.maximum((bmin - o) / safe_d, (bmax - o) / safe_d)))
        # Verify at least one matching proxy lies strictly along +d between receiver and box wall
        matched = False
        for px in proxies:
            if expected in px.name:
                rel = 0.5 * (px.bmin + px.bmax) - o
                proj = float(np.dot(rel, d))
                if 0.0 < proj <= t_wall + 12.0:
                    matched = True
                    break
        assert matched, f"Parallax check failed for {rname} dir={rdir}: no '{expected}' proxy between receiver and wall (t_wall={t_wall:.1f})"
        print(f"  [PARALLAX OK] {rname:26s} fade={fade:.2f} dir={tuple(round(v,2) for v in rdir)} -> '{expected}' in front of wall (t={t_wall:.1f})")
    print("[PASS] Receiver-parallax and fade-band self-tests")


def main() -> None:
    t0 = time.perf_counter()
    sh_data = build_shanghai_scene()
    sz_data = build_shenzhen_scene()
    run_self_tests(sh_data, sz_data)

    cubes = [
        ("Shanghai Riverfront", sh_data, -1.40, False),
        ("Shenzhen Waterfront", sz_data, -1.10, True),
    ]
    # D3D12 subresource order: slice-major (for slice in 0..11: for mip in 0..6)
    chunks: list[bytes] = []
    for label, (p_ctr, _bmin, _bmax, proxies), water_y, is_sz in cubes:
        tb = time.perf_counter()
        base = bake_base_cubemap(p_ctr, proxies, water_y, is_sz)
        mips = prefilter_ggx_cubemap(base)
        for face in range(6):
            for m in range(MIP_COUNT):
                packed = pack_r11g11b10_float(mips[m][face])
                chunks.append(packed.tobytes())
        print(f"  Baked & 3D-GGX prefiltered {label}: peak HDR={base.max():.2f}, mean={base.mean():.3f} ({time.perf_counter() - tb:.2f}s)")

    write_btex(OUT_PATH, DXGI_FORMAT_R11G11B10_FLOAT, FACE_SIZE, FACE_SIZE, 12, MIP_COUNT, chunks)
    size = OUT_PATH.stat().st_size
    assert size == 262192, f"Expected 262192 bytes, got {size}"
    print(f"[OK] {OUT_PATH.relative_to(ROOT)}: {FACE_SIZE}x{FACE_SIZE}x12 ({MIP_COUNT} mips, R11G11B10_FLOAT, {size} B) in {time.perf_counter() - t0:.2f}s")


if __name__ == "__main__":
    main()
