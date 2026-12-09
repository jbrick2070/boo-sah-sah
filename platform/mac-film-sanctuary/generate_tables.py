#!/usr/bin/env python3
"""Extract the sanctuary sun knot from the checked-in HLSL sky tables."""
from pathlib import Path
import re,sys
source=Path('assets/shaders/m2_mesh.hlsl').read_text()
out='// First 72 source entries correspond to the fixed -6.5 degree sanctuary sun.\n'
for name in ('kSkyRayleigh','kSkyMie'):
    match=re.search(r'static const uint '+name+r'\[720\]\s*=\s*\{(.*?)\};',source,re.S)
    if not match: raise SystemExit('Source sky table was not found')
    values=re.findall(r'0x[0-9A-Fa-f]+u',match.group(1))
    if len(values)!=720: raise SystemExit('Source sky table size changed')
    values=values[:72]
    out+='constant uint sanctuary'+name+'[72] = {\n'+''.join('    '+', '.join(values[i:i+9])+',\n' for i in range(0,72,9))+'};\n'
path=Path('platform/mac-film-sanctuary/SkyTables.metal')
if '--check' in sys.argv:
    if path.read_text()!=out: raise SystemExit('Sanctuary sky tables differ from source')
else: path.write_text(out)
