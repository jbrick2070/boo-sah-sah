#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
bin="$(mktemp -t boo-film-coordinator.XXXXXX)"
trap 'rm -f "$bin"' EXIT HUP INT TERM
xcrun clang++ -std=c++20 -O2 -fobjc-arc -DBOO_AUDIO_VERIFY -Iinclude platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-audio/FilmAudioCoordinator.mm platform/mac-film-audio/verify_coordinator.mm src/audio/engine.cpp -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreAudio -o "$bin"
"$bin" "${1:---offline}" "$PWD/assets"
