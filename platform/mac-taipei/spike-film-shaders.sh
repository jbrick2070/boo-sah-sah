#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")"

build=".build"
mkdir -p "$build"

if ! bash fetch-spv.sh; then
    echo "METALLIB FAILED"
    exit 1
fi

stages=(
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

tmp_log="$(mktemp "${TMPDIR:-/tmp}/film-spike.XXXXXX")"
trap 'rm -f "$tmp_log"' EXIT

air_files=()
failures=0

first_error_line() {
    local log="$1"
    local line
    line="$(grep -m1 -E 'error:|ERROR:' "$log" || true)"
    if [[ -z "$line" ]]; then
        line="$(grep -m1 -v '^[[:space:]]*$' "$log" || true)"
    fi
    printf '%s' "${line:-unknown error}"
}

for stage in "${stages[@]}"; do
    spv="$build/$stage.spv"
    msl="$build/$stage.metal"
    air="$build/$stage.air"

    if [[ ! -f "$spv" ]]; then
        echo "$stage: FAIL missing $spv"
        ((failures++))
        continue
    fi

    rename_args=()
    case "$stage" in
        m2-mesh-glass-ps)  rename_args=(--rename-entry-point PSMain PSMainGlass frag) ;;
        m2-mesh-cutout-ps) rename_args=(--rename-entry-point PSMain PSMainCutout frag) ;;
    esac

    if ! spirv-cross "$spv" --msl ${rename_args[@]+"${rename_args[@]}"} --output "$msl" >"$tmp_log" 2>&1; then
        echo "$stage: FAIL $(first_error_line "$tmp_log")"
        ((failures++))
        continue
    fi

    if ! timeout 300 xcrun metal -std=metal4.0 -c "$msl" -o "$air" >"$tmp_log" 2>&1; then
        rc=$?
        if [[ $rc -eq 124 ]]; then
            echo "$stage: FAIL metal compile timed out (300s)"
        else
            echo "$stage: FAIL $(first_error_line "$tmp_log")"
        fi
        ((failures++))
        continue
    fi

    echo "$stage: OK"
    air_files+=("$air")
done

if (( failures == 0 )) && xcrun metallib "${air_files[@]}" -o "$build/film-spike.metallib" >"$tmp_log" 2>&1; then
    echo "METALLIB LINKED"
    exit 0
else
    if (( failures == 0 )); then
        echo "metallib: FAIL $(first_error_line "$tmp_log")"
    fi
    echo "METALLIB FAILED"
    exit 1
fi
