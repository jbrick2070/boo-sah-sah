#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-live-controls.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun coremlcompiler compile platform/mac-director-probe/madame_n_director.mlmodel "$build" >/dev/null
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Iplatform/mac-film-director \
    platform/mac-film-live-controls/verify.mm platform/mac-film-live-controls/LiveControls.cpp platform/mac-film-live-controls/FilmLiveControls.mm \
    platform/mac-film-director/FilmDirectorAdapter.cpp platform/mac-film-director/Director.mm platform/mac-film-scene-constants/FilmSceneConstants.cpp platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-audio/FilmAudioCoordinator.mm \
    src/render/m1_scene.cpp src/render/city_modules.cpp src/inference/scripted_director.cpp src/audio/engine.cpp src/audio/audio_reactive.cpp src/core/json.cpp "$build/cues.cpp" "$build/support.cpp" \
    -framework Foundation -framework CoreML -framework AVFoundation -framework AudioToolbox -framework CoreAudio -Wl,-dead_strip -o "$build/test"
"$build/test" "$build/madame_n_director.mlmodelc" "$PWD/assets/cues/film_360s.json" "$PWD/assets"
