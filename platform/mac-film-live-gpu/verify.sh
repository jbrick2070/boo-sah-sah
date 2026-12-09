#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
shader="${1:?Usage: verify.sh VERIFIED_SHADER_DIRECTORY}"
for f in raster.metallib metal-bindings.json; do test -f "$shader/$f" || { echo "Missing $shader/$f" >&2; exit 1; }; done
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-live-gpu.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
revision=${BOO_FIXTURE_REV:-28846b53bf7defc6d12f3da74d9ffc26c470241b}
# The fixture pins the pre-integration renderer. Shared inputs must match that
# revision, even if unrelated player work has advanced HEAD.
deps=(include src platform/mac-scene-evaluator platform/mac-film-original-city/CityPacking.cpp platform/mac-film-original-city/CityPacking.hpp
    platform/mac-film-original-glass/OriginalGlassPass.inc platform/mac-film-mesh/FilmCamera.hpp platform/mac-film-mesh/TaipeiScene.hpp
    platform/mac-film-director platform/mac-film-live-controls/LiveControls.cpp platform/mac-film-live-controls/LiveControls.hpp
    platform/mac-film-live-scene/LiveScene.cpp platform/mac-film-live-scene/LiveScene.hpp platform/mac-film-scene-constants/FilmSceneConstants.cpp
    platform/mac-film-scene-constants/FilmSceneConstants.hpp platform/mac-director-probe/madame_n_director.mlmodel assets)
if ! git diff --quiet "$revision" -- "${deps[@]}" || [[ -n $(git status --porcelain --untracked-files=normal -- "${deps[@]}") ]]; then
    printf 'Fixture dependencies differ from pinned revision; use a matching clean checkout.\n' >&2; exit 1
fi
printf 'Source renderer revision: %s\n' "$revision"
printf 'Supplied shader artifact hashes:\n'
shasum -a 256 "$shader/raster.metallib" "$shader/metal-bindings.json"
git show "$revision:platform/mac-film-original-graph/OriginalOpaqueRenderer.h" > "$tmp/OriginalOpaqueRenderer.h"
git show "$revision:platform/mac-film-original-graph/OriginalOpaqueRenderer.mm" > "$tmp/OriginalOpaqueRenderer-source.mm"
python3 platform/mac-film-live-gpu/inject-fixture.py "$tmp/OriginalOpaqueRenderer-source.mm" "$tmp/fixture.mm"
xcrun coremlcompiler compile platform/mac-director-probe/madame_n_director.mlmodel "$tmp" >/dev/null
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$tmp/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$tmp/support.cpp"
python3 platform/mac-film-scene-constants/extract-reference.py "$tmp/reference.cpp"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-film-scene-constants \
    -iquote "$tmp" -iquote platform/mac-film-original-graph \
    platform/mac-film-live-gpu/verify.mm "$tmp/fixture.mm" platform/mac-film-live-scene/LiveScene.cpp platform/mac-film-live-controls/LiveControls.cpp \
    platform/mac-film-director/FilmDirectorAdapter.cpp platform/mac-film-director/Director.mm platform/mac-film-scene-constants/FilmSceneConstants.cpp \
    platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-original-city/CityPacking.cpp platform/mac-film-integration/Progress.cpp \
    src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
    src/inference/scripted_director.cpp src/audio/engine.cpp src/audio/audio_reactive.cpp src/core/json.cpp "$tmp/cues.cpp" "$tmp/support.cpp" "$tmp/reference.cpp" \
    -framework Foundation -framework Metal -framework CoreML -Wl,-dead_strip -o "$tmp/verify"
"$tmp/verify" "$PWD/assets" "$PWD/assets/cues/film_360s.json" "$shader" "$tmp/madame_n_director.mlmodelc"
if ! git diff --quiet "$revision" -- "${deps[@]}" || [[ -n $(git status --porcelain --untracked-files=normal -- "${deps[@]}") ]]; then
    printf 'Fixture dependencies changed during the run; discard the results.\n' >&2; exit 1
fi
