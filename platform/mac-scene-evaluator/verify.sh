#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-scene-packets.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-scene-evaluator/extract-source.py --check
python3 platform/mac-scene-evaluator/extract-test-reference.py "$build/windows-reference.cpp"
python3 platform/mac-scene-evaluator/extract-transform-reference.py "$build/windows-transform.cpp"
python3 platform/mac-film-mesh/extract-orchid-reference.py "$build/windows-pose.cpp"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-scene-evaluator/verify.cpp platform/mac-scene-evaluator/ScenePackets.cpp "$build/windows-reference.cpp" "$build/windows-pose.cpp" "$build/windows-transform.cpp" \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp -Wl,-dead_strip -o "$build/verify"
for case_name in missing corrupt incomplete nonfinite; do
    mkdir -p "$build/$case_name/physics"
    ln -s "$PWD/assets/meshes" "$build/$case_name/meshes"
done
printf 'invalid-baked-physics' > "$build/corrupt/physics/iris_mechanism.bphys"
"$build/verify" assets "$build/missing" "$build/corrupt" "$build/incomplete" "$build/nonfinite"
