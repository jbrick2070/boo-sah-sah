#!/usr/bin/env python3
"""Adapt the shared D3D fixture to read this packet's source Taipei-kit constants."""
from pathlib import Path
import sys
src=Path('platform/mac-film-shader-batch/mesh-d3d.cpp').read_text()
old='''                } draw{{18.5f, 0, 60, .08f}, n};'''
new='''                } draw{};
                memcpy(draw.kit,kitBytes.data(),sizeof(draw.kit));
                draw.base=n;'''
if src.count(old)!=1: raise SystemExit('D3D fixture changed; review city adapter')
src=src.replace(old,new)
needle='        auto drawAll = [&](bool refractive = false) {'
if src.count(needle)!=1: raise SystemExit('D3D draw loop changed; review city adapter')
src=src.replace(needle,'        const auto kitBytes=read("city-kit.bin");\n        must(kitBytes.size()==4*sizeof(float), "city kit constants");\n'+needle)
Path(sys.argv[1]).write_text(src)
