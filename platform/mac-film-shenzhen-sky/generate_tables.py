#!/usr/bin/env python3
"""Extract the Shenzhen sun knots from the checked-in HLSL sky tables."""
from pathlib import Path
import re,sys
source=Path('assets/shaders/m2_mesh.hlsl').read_text()
out='// First 144 source entries span the two knots surrounding the Shenzhen sun.\n'
for name in ('kSkyRayleigh','kSkyMie'):
    match=re.search(r'static const uint '+name+r'\[720\]\s*=\s*\{(.*?)\};',source,re.S)
    if not match: raise SystemExit('Source sky table was not found')
    values=re.findall(r'0x[0-9A-Fa-f]+u',match.group(1))
    if len(values)!=720: raise SystemExit('Source sky table size changed')
    values=values[:144]
    out+='constant uint shenzhen'+name+'[144] = {\n'+''.join('    '+', '.join(values[i:i+9])+',\n' for i in range(0,144,9))+'};\n'
path=Path('platform/mac-film-shenzhen-sky/SkyTables.metal')
if '--check' in sys.argv:
    if path.read_text()!=out: raise SystemExit('Shenzhen sky tables differ from source')
else: path.write_text(out)
