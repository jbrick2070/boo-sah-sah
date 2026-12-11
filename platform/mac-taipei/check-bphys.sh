#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

build=".build"
app_bin="$build/Taipei Preview.app/Contents/MacOS/TaipeiPreview"
ref_bin="$build/bphys_ref"
physics_dir="../../assets/physics"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/taipei-bphys-check.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

need_spv=0
if [[ ! -d "$build" ]]; then
    need_spv=1
else
    for stage in fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment; do
        if [[ ! -f "$build/$stage.spv" ]]; then
            need_spv=1
            break
        fi
    done
fi

build_log="$tmp_dir/build.log"
if (( need_spv )); then
    if ! bash fetch-spv.sh >"$build_log" 2>&1; then
        tail -n 20 "$build_log" >&2
        echo "BPHYS FAIL"
        exit 1
    fi
fi
if ! bash build.sh >>"$build_log" 2>&1; then
    tail -n 20 "$build_log" >&2
    echo "BPHYS FAIL"
    exit 1
fi

tracks=(parcel_winch iris_mechanism taipei_damper canopy_cloth wind_banner)

track_times() {
    python3 - "$physics_dir/$1.bphys" <<'PY'
import struct
import sys

with open(sys.argv[1], "rb") as f:
    data = f.read()

magic, ver, count = struct.unpack_from("<4sII", data, 0)
assert magic == b"BPHY" and ver in (1, 2)
off = 12
spans = []
for _ in range(count):
    first_t, rate, keys = struct.unpack_from("<ffI", data, off + 32)
    off += 44 + keys * 28
    last_t = first_t + (keys - 1) / rate if keys else first_t
    spans.append((first_t, last_t))

if ver >= 2:
    (grids,) = struct.unpack_from("<I", data, off)
    off += 4
    for _ in range(grids):
        first_t, rate, _scale, nodes, keys = struct.unpack_from("<fffII", data, off + 32)
        off += 52 + keys * nodes * 3 * 2
        last_t = first_t + (keys - 1) / rate if keys else first_t
        spans.append((first_t, last_t))

spans.sort()
merged = []
for lo, hi in spans:
    if merged and lo <= merged[-1][1] + 1e-4:
        merged[-1] = (merged[-1][0], max(merged[-1][1], hi))
    else:
        merged.append((lo, hi))

total_len = sum(hi - lo for lo, hi in merged)
assert total_len > 0.0

out = []
for frac in (0.25, 0.5, 0.9):
    target = frac * total_len
    acc = 0.0
    chosen = merged[-1][1]
    for lo, hi in merged:
        seg = hi - lo
        if acc + seg >= target - 1e-7:
            chosen = lo + (target - acc)
            break
        acc += seg
    out.append(f"{chosen:.9g}")

print(" ".join(out))
PY
}

failures=0
checked=0

for track in "${tracks[@]}"; do
    read -r t1 t2 t3 <<<"$(track_times "$track")"
    for t in "$t1" "$t2" "$t3"; do
        swift_out="$tmp_dir/${track}_${t}_swift.txt"
        cpp_out="$tmp_dir/${track}_${t}_cpp.txt"
        if ! "$app_bin" --bphys-dump "$track" "$t" >"$swift_out" 2>"$tmp_dir/swift.err"; then
            cat "$tmp_dir/swift.err" >&2
            printf '%-16s  t=%-10s  FAIL (TaipeiPreview)\n' "$track" "${t}s"
            failures=$((failures + 1))
            continue
        fi
        if ! "$ref_bin" "$track" "$t" >"$cpp_out" 2>"$tmp_dir/cpp.err"; then
            cat "$tmp_dir/cpp.err" >&2
            printf '%-16s  t=%-10s  FAIL (bphys_ref)\n' "$track" "${t}s"
            failures=$((failures + 1))
            continue
        fi
        if [[ ! -s "$swift_out" || ! -s "$cpp_out" ]]; then
            printf '%-16s  t=%-10s  FAIL (empty output)\n' "$track" "${t}s"
            failures=$((failures + 1))
            continue
        fi
        if ! diff -u "$cpp_out" "$swift_out" >"$tmp_dir/diff.txt"; then
            head -n 30 "$tmp_dir/diff.txt" >&2
            printf '%-16s  t=%-10s  FAIL (diff mismatch)\n' "$track" "${t}s"
            failures=$((failures + 1))
            continue
        fi
        lines="$(wc -l <"$swift_out" | tr -d ' ')"
        tail_line="$(tail -n 1 "$swift_out")"
        printf '%-16s  t=%-10s  OK (%s lines, tail=%s)\n' "$track" "${t}s" "$lines" "$tail_line"
        checked=$((checked + 1))
    done
done

if (( failures == 0 && checked == 15 )); then
    echo "BPHYS OK"
else
    echo "BPHYS FAIL ($failures)"
    exit 1
fi
