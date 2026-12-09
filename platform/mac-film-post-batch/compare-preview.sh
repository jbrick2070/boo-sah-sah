#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
translated="${1:?Usage: compare-preview.sh <translated-build>}"
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-post-preview.XXXXXX")
trap 'rm -rf "$work"' EXIT
for name in fullscreen bloom-down bloom-up composite-vertex composite-fragment; do xcrun metal -c "platform/mac-taipei/generated/$name.metal" -o "$work/$name.air"; done
xcrun metallib "$work"/*.air -o "$work/post.metallib"
python3 platform/mac-film-post-batch/check-build.py "$translated" "$work/source-hashes.json"
python3 platform/mac-film-post-batch/make-fixtures.py "$work"
xcrun swiftc -O platform/mac-film-post-batch/fixture.swift -o "$work/fixture"
"$work/fixture" "$translated" "$work"
"$work/fixture" "$work" "$work" --prototype
python3 - "$work" <<'PY'
import math,pathlib,struct,sys
p=pathlib.Path(sys.argv[1])
for name in ['down-first','down-later','up','up-add','composite-film','composite-nodof','composite-aov']:
 a=(p/('metal-'+name+'.rgba16f')).read_bytes();b=(p/('preview-'+name+'.rgba16f')).read_bytes()
 if len(a)!=len(b):raise SystemExit('image sizes differ')
 x=struct.unpack('<'+'e'*(len(a)//2),a);y=struct.unpack('<'+'e'*(len(b)//2),b)
 if not all(math.isfinite(v) for v in (*x,*y)):raise SystemExit('nonfinite image')
 d=[abs(i-j) for i,j in zip(x,y)];count=sum(i!=j for i,j in zip(x,y))
 print(name,'unequal components',count,'max error',max(d))
 if count:raise SystemExit('current source and prototype differ in '+name)
print('PASS current source and prototype post shaders produce identical fixture pixels')
PY
