#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")"

quiet=0
force_fetch=0
for arg in "$@"; do
    case "$arg" in
        --quiet) quiet=1 ;;
        --fetch) force_fetch=1 ;;
    esac
done

build=".build"
macos_min="26.0"
mkdir -p "$build"

stages=(
    fullscreen
    tensor
    bloom-down
    bloom-up
    composite-vertex
    composite-fragment
    m2-mesh-vs
    m2-depth-cutout-ps
    m2-mesh-ps
    m2-mesh-glass-ps
    m2-mesh-cutout-ps
    m2-sky-vs
    m2-sky-ps
    m2-facade-ps
    particles-compute
    particles-vertex
    particles-fragment
    present-fragment
)

need_fetch=$force_fetch
if (( ! need_fetch )); then
    for stage in "${stages[@]}"; do
        if [[ ! -f "$build/$stage.spv" ]]; then
            need_fetch=1
            break
        fi
    done
fi

if (( need_fetch )); then
    if ! bash fetch-spv.sh; then
        echo "METALLIB FAILED"
        exit 1
    fi
fi

python3 -I shader-cache.py || exit 1
tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/film-metallib.XXXXXX")"
tmp_log="$tmp_dir/compile.log"
trap 'rm -rf "$tmp_dir"' EXIT

first_error_line() {
    local log="$1"
    local line
    line="$(grep -m1 -E 'error:|ERROR:' "$log" || true)"
    if [[ -z "$line" ]]; then
        line="$(grep -m1 -v '^[[:space:]]*$' "$log" || true)"
    fi
    printf '%s' "${line:-unknown error}"
}

# Normalize Vulkan-shifted SPIR-V Binding decorations using the shifts declared in compile-shaders.ps1
# so spirv-cross --msl-decoration-binding emits deterministic HLSL-register-derived Metal indices:
#   bN (UBO)            -> buffer(vk - b_shift)          [0..3]
#   tN (SRV SSBO)       -> buffer((vk - t_shift) + 4)    [4..23]
#   uN (UAV SSBO)       -> buffer((vk - u_shift) + 24)   [24..30]
#   tN (SRV Texture)    -> texture(vk - t_shift)         [0..23]
#   uN (UAV Texture)    -> texture((vk - u_shift) + 24)  [24..31]
#   sN (Sampler)        -> sampler(vk - s_shift)         [0..15]
if ! python3 - "compile-shaders.ps1" "$build" "$tmp_dir" "${stages[@]}" >"$tmp_log" 2>&1 <<'PY'
import os
import re
import struct
import sys

ps1_path, build_dir, tmp_dir = sys.argv[1:4]
stages = sys.argv[4:]

ps1_text = open(ps1_path, "r", encoding="utf-8").read()
shifts = {}
for flag, key in (
    ("-fvk-b-shift", "b"),
    ("-fvk-t-shift", "t"),
    ("-fvk-s-shift", "s"),
    ("-fvk-u-shift", "u"),
):
    m = re.search(re.escape(flag) + r"['\"]?\s*,\s*['\"]?(\d+)['\"]?", ps1_text)
    if not m:
        raise RuntimeError(f"Could not parse {flag} from {ps1_path}")
    shifts[key] = int(m.group(1))

b_shift, t_shift, s_shift, u_shift = shifts["b"], shifts["t"], shifts["s"], shifts["u"]
with open(os.path.join(tmp_dir, "shifts.txt"), "w", encoding="utf-8") as sf:
    sf.write(f"{b_shift} {t_shift} {s_shift} {u_shift}\n")

for stage in stages:
    in_path = os.path.join(build_dir, f"{stage}.spv")
    out_path = os.path.join(tmp_dir, f"{stage}.spv")
    data = open(in_path, "rb").read()
    if len(data) < 20 or (len(data) % 4) != 0:
        raise RuntimeError(f"Invalid SPIR-V binary: {in_path}")
    words = list(struct.unpack(f"<{len(data) // 4}I", data))
    if words[0] != 0x07230203:
        raise RuntimeError(f"Invalid SPIR-V magic in {in_path}")

    type_kind = {}
    ptr_pointee = {}
    var_type = {}
    i = 5
    while i < len(words):
        wc = words[i] >> 16
        op = words[i] & 0xFFFF
        if wc == 0:
            raise RuntimeError(f"Corrupt instruction word in {in_path} at {i}")
        if op == 25:  # OpTypeImage
            type_kind[words[i + 1]] = "texture"
        elif op == 26:  # OpTypeSampler
            type_kind[words[i + 1]] = "sampler"
        elif op in (28, 29):  # OpTypeArray / OpTypeRuntimeArray
            if words[i + 2] in type_kind:
                type_kind[words[i + 1]] = type_kind[words[i + 2]]
        elif op == 30:  # OpTypeStruct
            type_kind[words[i + 1]] = "buffer"
        elif op == 32:  # OpTypePointer
            ptr_pointee[words[i + 1]] = words[i + 3]
        elif op == 59:  # OpVariable
            var_type[words[i + 2]] = words[i + 1]
        i += wc

    for tid, elem in list(ptr_pointee.items()):
        if elem in type_kind:
            type_kind[tid] = type_kind[elem]

    i = 5
    while i < len(words):
        wc = words[i] >> 16
        op = words[i] & 0xFFFF
        if op == 71 and wc >= 4 and words[i + 2] == 33:  # OpDecorate %target Binding <vk>
            target = words[i + 1]
            vk = words[i + 3]
            kind = type_kind.get(var_type.get(target, 0), "buffer")
            if kind == "texture":
                msl = (vk - u_shift + 24) if vk >= u_shift else (vk - t_shift)
                limit = 128
            elif kind == "sampler":
                msl = vk - s_shift
                limit = 16
            else:
                if vk >= u_shift:
                    msl = (vk - u_shift) + 24
                elif vk >= t_shift:
                    msl = (vk - t_shift) + 4
                else:
                    msl = vk - b_shift
                limit = 31
            if msl < 0 or msl >= limit:
                raise RuntimeError(f"{stage}: out-of-range MSL {kind}({msl}) from vk binding {vk}")
            words[i + 3] = msl
        i += wc

    with open(out_path, "wb") as out_f:
        out_f.write(struct.pack(f"<{len(words)}I", *words))
PY
then
    echo "spv-unshift: FAIL $(first_error_line "$tmp_log")"
    echo "METALLIB FAILED"
    exit 1
fi

air_files=()
failures=0

for stage in "${stages[@]}"; do
    norm_spv="$tmp_dir/$stage.spv"
    case "$stage" in
        fullscreen|tensor|bloom-down|bloom-up|composite-vertex|composite-fragment)
            msl="$build/film-$stage.metal"
            air="$build/film-$stage.air"
            ;;
        *)
            msl="$build/$stage.metal"
            air="$build/$stage.air"
            ;;
    esac

    rename_args=()
    case "$stage" in
        m2-mesh-glass-ps)  rename_args=(--rename-entry-point PSMain PSMainGlass frag) ;;
        m2-mesh-cutout-ps) rename_args=(--rename-entry-point PSMain PSMainCutout frag) ;;
    esac

    if ! spirv-cross "$norm_spv" --msl --msl-decoration-binding ${rename_args[@]+"${rename_args[@]}"} --output "$msl" >"$tmp_log" 2>&1; then
        echo "$stage: FAIL $(first_error_line "$tmp_log")"
        ((failures++))
        continue
    fi

    # Strip SPIRV-Cross precise:: qualifiers (safe under Metal default fast-math, verified 0.00 dB PSNR delta)
    # and unreachable Windows benchmark UAV atomics (verified buffer is never read on Mac and blocks Apple TBDR scheduling).
    case "$stage" in
        m2-mesh-ps|m2-mesh-glass-ps)
            sed -i '' 's/precise:://g; s/atomic_fetch_or_explicit([^;]*)/0u/g' "$msl"
            ;;
        m2-mesh-cutout-ps|m2-sky-ps|composite-fragment)
            sed -i '' 's/precise:://g' "$msl"
            ;;
    esac

    timeout 300 xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c "$msl" -o "$air" >"$tmp_log" 2>&1
    rc=$?
    if (( rc != 0 )); then
        if [[ $rc -eq 124 ]]; then
            echo "$stage: FAIL metal compile timed out (300s)"
        else
            echo "$stage: FAIL $(first_error_line "$tmp_log")"
        fi
        ((failures++))
        continue
    fi

    if (( ! quiet )); then
        echo "$stage: OK"
    fi
    air_files+=("$air")
done

# Split-raster companion of the authored raster PSMain (single-shading High split, mixed coverage). A deterministic text
# variant of the already generated, post-sed m2-mesh-ps.metal: ONLY the entry name, the output struct and the final guide
# stores change. The original emitted PSMain is not touched. Every anchor is asserted exactly once; any drift fails the build.
split_msl="$build/m2-mesh-ps-split-raster.metal"
split_air="$build/m2-mesh-ps-split-raster.air"
if ! python3 -I - "$build/m2-mesh-ps.metal" "$split_msl" >"$tmp_log" 2>&1 <<'PYSPLIT'
import re
import struct
import sys

src_path, dst_path = sys.argv[1:3]
text = open(src_path, "r", encoding="utf-8").read().rstrip() + "\n"
far_bits = struct.unpack("<I", struct.pack("<f", 600000.0))[0]

def once(needle, what):
    n = text.count(needle)
    if n != 1:
        raise RuntimeError(f"split-raster anchor '{what}' found {n} times, expected exactly 1")

struct_old = (
    "struct PSMain_out\n{\n"
    "    float4 out_var_SV_Target0 [[color(0)]];\n"
    "    float out_var_SV_Target1 [[color(1)]];\n"
    "    float out_var_SV_Target7 [[color(7)]];\n"
    "};\n"
)
struct_new = (
    "struct PSMainSplitRaster_out\n{\n"
    "    float4 out_var_SV_Target0 [[color(0)]];\n"
    "    float out_var_SV_Target1 [[color(1)]];\n"
    "    float4 split_guide_normal_roughness [[color(2)]];\n"
    "    float4 split_guide_diffuse_hit [[color(3)]];\n"
    "    float4 split_guide_specular_hit [[color(4)]];\n"
    "    uint4 split_guide_modulation_viewz [[color(5)]];\n"
    "    float out_var_SV_Target7 [[color(7)]];\n"
    "};\n"
)
once(struct_old, "output struct")
once("fragment PSMain_out PSMain(", "entry signature")
once("    PSMain_out out = {};\n", "output local")
tail_old = "    return out;\n}\n"
once(tail_old, "final return")
if text.count("return out;") != 1 or text.count("PSMain_out") != 3:
    raise RuntimeError("split-raster: unexpected PSMain_out / return count")
if not text.endswith(tail_old):
    raise RuntimeError("split-raster: the PSMain return is not the end of the translation unit")
for target in ("out.out_var_SV_Target0 = ", "out.out_var_SV_Target1 = ", "out.out_var_SV_Target7 = "):
    if text.count(target) != 1:
        raise RuntimeError(f"split-raster: expected exactly one '{target}' assignment")

# Signature parameter list must stay byte identical (same bindings, including the 32-byte Draw buffer).
m = re.search(r"fragment PSMain_out PSMain\((.*)\)\n\{\n", text)
if not m:
    raise RuntimeError("split-raster: cannot isolate the PSMain parameter list")
params = m.group(1)

out = text.replace(struct_old, struct_new)
out = out.replace("fragment PSMain_out PSMain(", "fragment PSMainSplitRaster_out PSMainSplitRaster(")
out = out.replace("    PSMain_out out = {};\n", "    PSMainSplitRaster_out out = {};\n")
tail_new = (
    "    // Raster owns this pixel: replace every split guide, with zero lighting guides and the far view-depth sentinel asuint(600000.0).\n"
    "    out.split_guide_normal_roughness = float4(0.0);\n"
    "    out.split_guide_diffuse_hit = float4(0.0);\n"
    "    out.split_guide_specular_hit = float4(0.0);\n"
    f"    out.split_guide_modulation_viewz = uint4(0u, 0u, 0u, {far_bits}u);\n"
    "    return out;\n"
    "}\n"
)
out = out[: -len(tail_old)] + tail_new
m2 = re.search(r"fragment PSMainSplitRaster_out PSMainSplitRaster\((.*)\)\n\{\n", out)
if not m2 or m2.group(1) != params:
    raise RuntimeError("split-raster: parameter list changed")
if "PSMain_out" in out or "PSMain(" in out:
    raise RuntimeError("split-raster: leftover original names")
open(dst_path, "w", encoding="utf-8").write(out)
print(f"split-raster: {len(out.splitlines())} lines, sentinel bits {far_bits}")
PYSPLIT
then
    echo "m2-mesh-ps-split-raster: FAIL $(tail -n 1 "$tmp_log")"
    ((failures++))
elif ! timeout 300 xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c "$split_msl" -o "$split_air" >"$tmp_log" 2>&1; then
    echo "m2-mesh-ps-split-raster: FAIL $(first_error_line "$tmp_log")"
    ((failures++))
else
    if (( ! quiet )); then
        echo "m2-mesh-ps-split-raster: OK"
    fi
    air_files+=("$split_air")
fi

timeout 300 xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c "SirenCaustics.metal" -o "$build/film-siren.air" >"$tmp_log" 2>&1
rc=$?
if (( rc != 0 )); then
    if [[ $rc -eq 124 ]]; then
        echo "siren: FAIL metal compile timed out (300s)"
    else
        echo "siren: FAIL $(first_error_line "$tmp_log")"
    fi
    ((failures++))
else
    if (( ! quiet )); then
        echo "siren: OK"
    fi
    air_files+=("$build/film-siren.air")
fi

if (( failures > 0 )); then
    echo "METALLIB FAILED"
    exit 1
fi

# Verify MSL resource indices against docs/shader-reflection/*.json and assert PSMain variant agreement.
if ! python3 - "../../docs/shader-reflection" "$build" "$tmp_dir/shifts.txt" "$quiet" "${stages[@]}" m2-mesh-ps-split-raster <<'PY'
import json
import os
import re
import subprocess
import sys

refl_dir, build_dir, shifts_path, quiet_arg = sys.argv[1:5]
quiet = int(quiet_arg) != 0
stages = sys.argv[5:]

b_shift, t_shift, s_shift, u_shift = [int(x) for x in open(shifts_path, "r", encoding="utf-8").read().split()]

def expected_binding(cat, vk):
    if cat == "ubos":
        return ("buffer", vk - b_shift)
    if cat == "ssbos":
        if vk >= u_shift:
            return ("buffer", (vk - u_shift) + 24)
        return ("buffer", (vk - t_shift) + 4)
    if cat == "separate_images":
        return ("texture", vk - t_shift)
    if cat in ("storage_images", "images"):
        return ("texture", (vk - u_shift) + 24)
    if cat == "separate_samplers":
        return ("sampler", vk - s_shift)
    raise RuntimeError(f"Unknown reflection category {cat}")

entry_re = re.compile(r"\b(?:vertex|fragment|kernel)\s+\S+\s+[A-Za-z0-9_]+\s*\((.*?)\)\s*\{", re.S)
attr_re = re.compile(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\[\[\s*(buffer|texture|sampler)\s*\(\s*(\d+)\s*\)\s*\]\]")

shared_post_stages = {"fullscreen", "tensor", "bloom-down", "bloom-up", "composite-vertex", "composite-fragment"}
all_stage_bindings = {}
errors = []

for stage in stages:
    # The split-raster companion is a text variant of m2-mesh-ps: same resources, so it is checked against m2-mesh-ps reflection.
    refl_stage = "m2-mesh-ps" if stage == "m2-mesh-ps-split-raster" else stage
    refl_path = os.path.join(refl_dir, f"{refl_stage}.json")
    if os.path.isfile(refl_path):
        refl = json.load(open(refl_path, "r", encoding="utf-8"))
    else:
        spv_path = os.path.join(build_dir, f"{refl_stage}.spv")
        refl_raw = subprocess.check_output(["spirv-cross", spv_path, "--reflect"], text=True)
        refl = json.loads(refl_raw)
    msl_name = f"film-{stage}.metal" if stage in shared_post_stages else f"{stage}.metal"
    msl_path = os.path.join(build_dir, msl_name)
    msl_text = open(msl_path, "r", encoding="utf-8").read()

    m_entry = entry_re.search(msl_text)
    if not m_entry:
        errors.append(f"{stage}: could not find MSL entry point signature")
        continue
    sig = m_entry.group(1)
    msl_map = {}
    for var_name, kind, idx_s in attr_re.findall(sig):
        msl_map[var_name] = (kind, int(idx_s))

    stage_record = {"buffers": {}, "textures": {}, "samplers": {}}
    printable = []
    for cat in ("ubos", "ssbos", "separate_images", "storage_images", "images", "separate_samplers"):
        for res in refl.get(cat, []):
            raw_name = res["name"]
            # UBOs reflect as "type.<CBufferName>" while MSL names the parameter "<CBufferName>".
            short_name = raw_name[5:] if raw_name.startswith("type.") else raw_name
            vk = int(res["binding"])
            exp_kind, exp_idx = expected_binding(cat, vk)
            actual = msl_map.get(short_name) or msl_map.get(raw_name)
            if actual is None:
                errors.append(f"{stage}: missing {short_name} in MSL signature (expected {exp_kind}({exp_idx}))")
                continue
            if actual != (exp_kind, exp_idx):
                errors.append(
                    f"{stage}: {short_name} got {actual[0]}({actual[1]}), expected {exp_kind}({exp_idx}) from vk={vk}"
                )
                continue
            plural = exp_kind + "s"
            stage_record[plural][short_name] = exp_idx
            if raw_name != short_name:
                stage_record[plural][raw_name] = exp_idx
            printable.append((short_name, exp_kind, exp_idx))

    # A new shader texture must not silently disappear from the generated manifest
    # when the checked-in reflection predates the current HLSL.
    for name, (kind, index) in msl_map.items():
        if kind == "texture" and name not in stage_record["textures"]:
            errors.append(f"{stage}: texture '{name}' at {index} missing from reflection; regenerate {refl_path}")
    all_stage_bindings[stage] = stage_record
    if not quiet:
        summary = ", ".join(f"{n} -> {k}({i})" for n, k, i in printable) if printable else "(no resources)"
        print(f"  [{stage}] {summary}")

# Parse native MSL SIREN64 kernels (Metal 4 tensor + scalar fallback) from SirenCaustics.metal so
# FilmMeshPass.swift binds them by reflected parameter name from film-bindings.json too.
siren_text = open("SirenCaustics.metal", "r", encoding="utf-8").read()
for stage_name, fn_name in (("siren-tensor", "taipeiSirenCaustics"), ("siren-scalar", "taipeiSirenCausticsScalar")):
    m_fn = re.search(r"\bkernel\s+void\s+" + re.escape(fn_name) + r"\s*\((.*?)\)\s*\{", siren_text, re.S)
    if not m_fn:
        errors.append(f"{stage_name}: could not find kernel {fn_name} in SirenCaustics.metal")
        continue
    stage_record = {"buffers": {}, "textures": {}, "samplers": {}}
    printable = []
    for var_name, kind, idx_s in attr_re.findall(m_fn.group(1)):
        plural = kind + "s"
        idx = int(idx_s)
        stage_record[plural][var_name] = idx
        printable.append((var_name, kind, idx))
    for req_kind, req_name in (("buffers", "parameters"), ("buffers", "weights"), ("textures", "field")):
        if req_name not in stage_record[req_kind]:
            errors.append(f"{stage_name}: missing {req_kind[:-1]} '{req_name}' in {fn_name}")
    all_stage_bindings[stage_name] = stage_record
    if not quiet:
        summary = ", ".join(f"{n} -> {k}({i})" for n, k, i in printable)
        print(f"  [{stage_name}] {summary}")

# Hard check: m2-mesh-glass-ps and m2-mesh-cutout-ps (and sibling m2 stages) must agree with m2-mesh-ps
base_ps = all_stage_bindings.get("m2-mesh-ps", {})
if all_stage_bindings.get("m2-mesh-ps-split-raster") != base_ps:
    errors.append("m2-mesh-ps-split-raster bindings differ from m2-mesh-ps")
for variant in ("m2-mesh-glass-ps", "m2-mesh-cutout-ps", "m2-depth-cutout-ps", "m2-sky-ps", "m2-facade-ps", "m2-mesh-ps-split-raster"):
    var_rec = all_stage_bindings.get(variant, {})
    for plural in ("buffers", "textures", "samplers"):
        base_map = base_ps.get(plural, {})
        var_map = var_rec.get(plural, {})
        for name, var_idx in var_map.items():
            if name in base_map and base_map[name] != var_idx:
                errors.append(
                    f"VARIANT MISMATCH {variant} vs m2-mesh-ps on {plural[:-1]} '{name}': {var_idx} != {base_map[name]}"
                )

if errors:
    for e in errors:
        print(f"BINDING CHECK FAIL: {e}", file=sys.stderr)
    sys.exit(1)

out_json = {
    "shifts": {"b": b_shift, "t": t_shift, "s": s_shift, "u": u_shift},
    "stages": all_stage_bindings,
}
with open(os.path.join(build_dir, "film-bindings.json"), "w", encoding="utf-8") as f:
    json.dump(out_json, f, indent=2, sort_keys=True)

if not quiet:
    print("BINDING CHECK OK (PSMain, PSMainGlass, PSMainCutout, PSDepthCutout, PSSky, PSMediaFacade agree)")
PY
then
    echo "METALLIB FAILED"
    exit 1
fi

if xcrun metallib "${air_files[@]}" -o "$build/film.metallib" >"$tmp_log" 2>&1; then
    if (( ! quiet )); then
        echo "METALLIB LINKED: $build/film.metallib"
    fi
    exit 0
else
    echo "metallib: FAIL $(first_error_line "$tmp_log")"
    echo "METALLIB FAILED"
    exit 1
fi
