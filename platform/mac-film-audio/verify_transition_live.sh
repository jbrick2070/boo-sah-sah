#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
bin="$(mktemp -t boo-transition-live.XXXXXX)"
trap 'rm -f "$bin"' EXIT HUP INT TERM
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-audio/SoundtrackTransition.mm platform/mac-film-audio/verify_transition_live.mm -framework Foundation -framework AVFoundation -framework AudioToolbox -o "$bin"
"$bin" "$PWD/assets"
