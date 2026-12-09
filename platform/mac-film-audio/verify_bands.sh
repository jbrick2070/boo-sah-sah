#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-bands.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Iplatform/mac-film-audio \
    platform/mac-film-audio/verify_bands.mm platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm \
    platform/mac-film-audio/FilmAudioCoordinator.mm src/audio/engine.cpp \
    -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreAudio -o "$build/test"
"$build/test" "$PWD/assets"
