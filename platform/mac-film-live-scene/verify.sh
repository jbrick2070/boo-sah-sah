#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-live-scene.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
xcrun coremlcompiler compile platform/mac-director-probe/madame_n_director.mlmodel "$tmp" >/dev/null
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$tmp/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$tmp/support.cpp"
python3 platform/mac-film-scene-constants/extract-reference.py "$tmp/reference.cpp"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-film-scene-constants \
    platform/mac-film-live-scene/verify.mm platform/mac-film-live-scene/LiveScene.cpp platform/mac-film-live-scene/FilmLiveScene.mm \
    platform/mac-film-live-controls/LiveControls.cpp platform/mac-film-director/FilmDirectorAdapter.cpp platform/mac-film-director/Director.mm \
    platform/mac-film-scene-constants/FilmSceneConstants.cpp platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-audio/FilmAudioCoordinator.mm \
    src/render/m1_scene.cpp src/render/city_modules.cpp src/inference/scripted_director.cpp src/audio/engine.cpp src/audio/audio_reactive.cpp src/core/json.cpp \
    "$tmp/cues.cpp" "$tmp/support.cpp" "$tmp/reference.cpp" -framework Foundation -framework CoreML -framework AVFoundation -framework AudioToolbox -framework CoreAudio \
    -Wl,-dead_strip -o "$tmp/verify"
"$tmp/verify" "$PWD/assets/cues/film_360s.json" "$PWD/assets" "$tmp/madame_n_director.mlmodelc"
