#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-scene-packets.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-scene-evaluator/extract-source.py --check
python3 platform/mac-scene-evaluator/extract-test-reference.py "$build/windows-reference.cpp"
python3 platform/mac-film-mesh/extract-orchid-reference.py "$build/windows-pose.cpp"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-scene-evaluator/verify.cpp platform/mac-scene-evaluator/ScenePackets.cpp "$build/windows-reference.cpp" "$build/windows-pose.cpp" \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets
