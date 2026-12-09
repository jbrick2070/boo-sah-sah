#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-transport.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-transport/extract-fade.py --check
python3 - "$build/CueBoundaries.hpp" <<'PY'
import json,pathlib,sys
j=json.loads(pathlib.Path('assets/cues/film_360s.json').read_text());scenes=j['scenes']
if j['sample_rate']!=48000 or j['duration_samples']!=17280000 or len(scenes)!=7:raise SystemExit('Unexpected film cue sheet')
starts=[x['start_sample'] for x in scenes];ends=[x['end_sample'] for x in scenes]
if starts[0]!=0 or ends[-1]!=j['duration_samples'] or starts[1:]!=ends[:-1]:raise SystemExit('Non-contiguous seven-act cue sheet')
values=starts+[ends[-1]]
pathlib.Path(sys.argv[1]).write_text('#pragma once\n#include <array>\n#include <cstdint>\nconstexpr std::array<int64_t,8> kCueBoundaries{'+','.join(map(str,values))+'};\n')
PY
xcrun clang++ -std=c++20 -O2 -Wall -Wextra -Werror -Iinclude -Iplatform/mac-film-transport/windows-shim -I"$build" src/core/clock.cpp platform/mac-film-transport/FilmTransport.cpp platform/mac-film-transport/verify.cpp -o "$build/verify"
"$build/verify"
xcrun clang++ -std=c++20 -O2 -Wall -Wextra -Werror -pthread -Iinclude -Iplatform/mac-film-transport/windows-shim src/core/clock.cpp platform/mac-film-transport/FilmTransport.cpp platform/mac-film-transport/verify-present.cpp -o "$build/verify-present"
"$build/verify-present"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -pthread -Iinclude -Iplatform/mac-film-transport/windows-shim -I"$build" \
    src/core/clock.cpp platform/mac-film-transport/FilmTransport.cpp platform/mac-film-transport/verify-audio.mm \
    platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm platform/mac-film-audio/FilmAudioCoordinator.mm src/audio/engine.cpp \
    -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreAudio -o "$build/verify-audio"
"$build/verify-audio" "$PWD/assets"
