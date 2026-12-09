#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-shared-camera.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
xcrun metal -c platform/mac-film-shared-camera/Projection.metal -o "$tmp/projection.air"
xcrun metallib "$tmp/projection.air" -o "$tmp/projection.metallib"
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$tmp/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$tmp/support.cpp"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render \
    platform/mac-film-shared-camera/verify.mm platform/mac-film-shared-camera/FilmSharedCamera.mm platform/mac-film-live-scene/FilmLiveScene.mm platform/mac-film-live-scene/LiveScene.cpp \
    platform/mac-film-live-controls/LiveControls.cpp platform/mac-film-director/FilmDirectorAdapter.cpp platform/mac-film-director/Director.mm platform/mac-film-scene-constants/FilmSceneConstants.cpp \
    src/render/m1_scene.cpp src/render/city_modules.cpp src/inference/scripted_director.cpp src/audio/engine.cpp src/audio/audio_reactive.cpp src/core/json.cpp "$tmp/cues.cpp" "$tmp/support.cpp" \
    -framework Foundation -framework Metal -framework CoreML -Wl,-dead_strip -o "$tmp/verify"
"$tmp/verify" "$PWD/assets/cues/film_360s.json" "$tmp/projection.metallib"
