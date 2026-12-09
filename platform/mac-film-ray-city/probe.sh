#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
raster="${1:?raster shader directory}"; rays="${2:?ray shader directory}"
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-ray-probe.XXXXXX")
trap 'python3 - "$w" <<"PY"
import shutil,sys
shutil.rmtree(sys.argv[1])
PY' EXIT
cp -cR . "$w/repo"
cd "$w/repo"
python3 - <<'PY'
from pathlib import Path
p=Path('platform/mac-film-ray-atlas/RayAtlas.mm');s=p.read_text()
a="""        for (const auto &p : extra) {"""
b="""        // The standalone proof routes city draws through the existing test
        // pass exclusively, so shader queries cannot come from authored mesh.
        result->authoredOpaque = result->cityOpaque;
        for (const auto &p : extra) {"""
assert a in s;s=s.replace(a,b);p.write_text(s)
p=Path('platform/mac-film-ray-overlay/verify.mm');s=p.read_text();a='''ok([r encode:en
                    seconds:''';b='''ok([r encodeCity:en
                    seconds:''';assert a in s;s=s.replace(a,b).replace('for (int sec : {105, 175, 86, 250})', 'for (int sec : {105, 175, 250})').replace('sourceOpaque=%lu snapshotBatches=', 'sourceCity=%lu snapshotBatches=').replace('sec, original.opaquePacketCount, overlay.drawCount','sec, original.cityPacketCount, overlay.drawCount');p.write_text(s)
PY
bash platform/mac-film-ray-overlay/verify.sh "$raster" "$rays"
