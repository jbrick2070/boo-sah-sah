#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-tensor-cues.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
python3 - "$build/source-phase.inc" <<'PY'
from pathlib import Path
import sys
source=Path('src/render/live_accelerators.cpp').read_text()
start=source.index('    float editionShiftArg = ',source.index('LiveAcceleratorOrchestra::evaluateTensorCausticField('))
end=source.index(';',start)+1
expr=source[start:end].replace('edition == Edition::Midnight','midnight')
Path(sys.argv[1]).write_text('static uint32_t sourcePhase(uint32_t deterministicSeed, bool midnight) {\n'+expr+'\nreturn std::bit_cast<uint32_t>(editionShiftArg);\n}\n')
PY
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core -I"$build" platform/mac-film-tensor/reference.cpp "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp -Wl,-dead_strip -o "$build/reference"
xcrun swiftc -O platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-tensor/main.swift -o "$build/swift"
"$build/reference" assets/cues/film_360s.json > "$build/reference.txt"
"$build/swift" assets/cues/film_360s.json > "$build/swift.txt"
diff -u "$build/reference.txt" "$build/swift.txt"
printf 'Full-film cue seed and Family/Midnight source phase boundary comparisons passed.\n'
xcrun swiftc -O platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-tensor/guard-test.swift -o "$build/guard-test"
"$build/guard-test" assets/cues/film_360s.json
xcrun metal -c platform/mac-taipei/generated/tensor.metal -o "$build/scalar.air"
xcrun metal -std=metal4.0 -c platform/mac-taipei/SirenCaustics.metal -o "$build/siren.air"
xcrun metallib "$build/scalar.air" "$build/siren.air" -o "$build/field.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -Isrc/render -c platform/mac-taipei/caustics.cpp -o "$build/caustics.o"
xcrun swiftc -O -import-objc-header platform/mac-taipei/caustics.h platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-tensor/field-test/main.swift "$build/caustics.o" -lc++ -o "$build/field-test"
"$build/field-test" "$build/field.metallib" assets/cues/film_360s.json
python3 - "$build" <<'PY'
import json, pathlib, sys
root=pathlib.Path(sys.argv[1]); source=json.load(open('assets/cues/film_360s.json'))
source['scenes'][2]['start_sample']+=1
(root/'bad.json').write_text(json.dumps(source))
PY
if "$build/swift" "$build/bad.json" >"$build/bad.log" 2>&1; then
    printf 'Invalid cue sheet was accepted\n' >&2; exit 1
fi
printf 'Malformed cue sheet was rejected.\n'
