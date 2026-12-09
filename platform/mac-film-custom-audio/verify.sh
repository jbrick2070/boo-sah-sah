#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-custom-decoder.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/verify.mm -framework Foundation -framework AVFoundation -o "$build/verify"
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-custom-audio/verify-handoff.mm -framework Foundation -o "$build/verify-handoff"
"$build/verify-handoff"
"$build/verify" "$build"
afconvert -f m4af -d aac "$build/stereo-48.wav" "$build/sample.m4a"
afconvert -f flac -d flac "$build/stereo-48.wav" "$build/sample.flac"
"$build/verify" "$build" "$build/sample.m4a" "$build/sample.flac"
if command -v ffmpeg >/dev/null; then
  ffmpeg -v error -y -i "$build/stereo-48.wav" -codec:a libmp3lame "$build/sample.mp3"
  "$build/verify" "$build" "$build/sample.mp3"
else
  echo 'SKIP MP3 fixture: ffmpeg is unavailable'
fi
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-custom-audio/verify-mixer.mm src/audio/engine.cpp -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreAudio -o "$build/verify-mixer"
"$build/verify-mixer" "$PWD/assets" "$build"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-audio/FilmAudioCoordinator.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-custom-audio/verify-coordinator.mm src/audio/engine.cpp -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreAudio -o "$build/verify-coordinator"
"$build/verify-coordinator" "$PWD/assets" "$build"
