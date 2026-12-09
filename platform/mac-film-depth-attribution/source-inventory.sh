#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-depth-inventory.XXXXXX")
cleanup(){ python3 - "$w" <<'PY'
from pathlib import Path
import shutil,sys
p=Path(sys.argv[1]);assert p.name.startswith('boo-depth-inventory.');shutil.rmtree(p)
PY
}
trap cleanup EXIT
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -iquote . -Iinclude platform/mac-film-depth-attribution/source-inventory.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-city/CityLayout.cpp src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp -Wl,-dead_strip -o "$w/inventory"
"$w/inventory"
