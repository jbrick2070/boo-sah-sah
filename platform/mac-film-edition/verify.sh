#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-edition.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun clang++ -std=c++20 -O2 -pthread platform/mac-film-edition/verify-state.cpp -o "$build/state"
"$build/state"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-audio/FilmAudioCoordinator.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-edition/verify-audio.mm src/audio/engine.cpp -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreAudio -o "$build/audio"
"$build/audio" "$PWD/assets"
