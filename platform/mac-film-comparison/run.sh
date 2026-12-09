#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
if [[ $# -ne 2 || ( "$1" != "fresh" && "$1" != "historical" ) ]]; then
    printf 'Usage: %s fresh|historical NEW_OUTPUT_DIRECTORY\n' "$0" >&2; exit 2
fi
mode="$1"; output="$2"
if [[ -e "$output" ]]; then printf 'Output already exists; choose a new directory: %s\n' "$output" >&2; exit 2; fi
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-comparison.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/report"
revision=$(git rev-parse HEAD)
workflow=(platform/mac-film-comparison/manifest.json platform/mac-film-comparison/compare.swift platform/mac-film-comparison/run.sh)
workflow_hashes=$(shasum -a 256 "${workflow[@]}")
xcrun swiftc -O platform/mac-film-comparison/compare.swift -o "$tmp/compare"
"$tmp/compare" --self-test
state='historical images from different earlier builds; repository revision is report-generation HEAD'
prefix="$tmp/frame.png"
dependencies=(assets include src/core src/render src/audio/engine.cpp src/inference/scripted_director.cpp
    platform/mac-taipei platform/mac-film-integration platform/mac-film-original-graph platform/mac-scene-evaluator
    platform/mac-film-city platform/mac-film-mesh platform/mac-film-ray-shadow platform/mac-shadow-mask
    platform/mac-film-orbital platform/mac-film-dawn platform/mac-film-sanctuary platform/mac-film-shenzhen-sky
    platform/mac-film-shanghai-sky platform/mac-film-particles platform/mac-film-rotor-wash platform/mac-film-codec
    platform/mac-film-director platform/mac-director-probe/madame_n_director.mlmodel platform/mac-film-core)
if [[ "$mode" == fresh ]]; then
    status=$(git status --porcelain --untracked-files=normal -- "${dependencies[@]}")
    if [[ -n "$status" ]]; then
        printf 'Fresh capture requires clean, committed renderer inputs; wait for in-progress work to be committed:\n%s\n' "$status" >&2
        exit 1
    fi
    state='renderer inputs clean at recorded revision; experimental offscreen defaults; director pilot and codec views off'
    # Leave the user's player untouched. The existing graph verifier builds in
    # its own temporary directory and writes seven required frames here.
    if ! env -u BOO_ORIGINAL_OPAQUE_DIR -u BOO_TEST_ORIGINAL_OPAQUE_DIR BOO_CAPTURE_ORCHID=1 \
        bash platform/mac-film-integration/verify.sh "$prefix" >"$tmp/capture.log" 2>&1; then
        tail -n 40 "$tmp/capture.log" >&2; exit 1
    fi
    if [[ $(git rev-parse HEAD) != "$revision" ]] || [[ -n $(git status --porcelain --untracked-files=normal -- "${dependencies[@]}") ]]; then
        printf 'Renderer inputs or HEAD changed during capture; no report was saved.\n' >&2; exit 1
    fi
fi
if [[ $(shasum -a 256 "${workflow[@]}") != "$workflow_hashes" ]]; then
    printf 'Comparison workflow changed during capture; no report was saved.\n' >&2; exit 1
fi
"$tmp/compare" "$root" "$mode" "$prefix" "$tmp/report" "$revision" "$state"
mkdir -p "$(dirname "$output")"
mv "$tmp/report" "$output"
printf 'Report: %s/report.md\n' "$output"
