#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

build=".build"
app_bin="$build/Taipei Preview.app/Contents/MacOS/TaipeiPreview"
ref_bin="$build/birds_ref"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/taipei-birds-check.XXXXXX")"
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
        echo "BIRDS FAIL"
        exit 1
    fi
fi
if ! bash build.sh >>"$build_log" 2>&1; then
    tail -n 20 "$build_log" >&2
    echo "BIRDS FAIL"
    exit 1
fi

times=(5 60 130 213 330)
failures=0
checked=0

for t in "${times[@]}"; do
    swift_out="$tmp_dir/birds_${t}_swift.txt"
    cpp_out="$tmp_dir/birds_${t}_cpp.txt"
    if ! "$app_bin" --birds-dump "$t" >"$swift_out" 2>"$tmp_dir/swift.err"; then
        cat "$tmp_dir/swift.err" >&2
        printf 't=%-4s  FAIL (TaipeiPreview)\n' "${t}s"
        failures=$((failures + 1))
        continue
    fi
    if ! "$ref_bin" "$t" >"$cpp_out" 2>"$tmp_dir/cpp.err"; then
        cat "$tmp_dir/cpp.err" >&2
        printf 't=%-4s  FAIL (birds_ref)\n' "${t}s"
        failures=$((failures + 1))
        continue
    fi
    if [[ ! -s "$swift_out" || ! -s "$cpp_out" ]]; then
        printf 't=%-4s  FAIL (empty output)\n' "${t}s"
        failures=$((failures + 1))
        continue
    fi
    if ! diff -u "$cpp_out" "$swift_out" >"$tmp_dir/diff.txt"; then
        head -n 30 "$tmp_dir/diff.txt" >&2
        printf 't=%-4s  FAIL (diff mismatch)\n' "${t}s"
        failures=$((failures + 1))
        continue
    fi
    header="$(head -n 1 "$swift_out")"
    lines="$(wc -l <"$swift_out" | tr -d ' ')"
    printf 't=%-4s  OK (%s | %s lines)\n' "${t}s" "$header" "$lines"
    checked=$((checked + 1))
done

if (( failures == 0 && checked == 5 )); then
    echo "BIRDS OK"
else
    echo "BIRDS FAIL ($failures)"
    exit 1
fi
