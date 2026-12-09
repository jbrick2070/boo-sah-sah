#!/usr/bin/env python3
"""Combine the per-material metrics and visualize both hardware masks."""
import importlib.util,json,pathlib,struct,sys
root,target=map(pathlib.Path,sys.argv[1:]);target.mkdir(parents=True,exist_ok=True)
base=pathlib.Path(__file__).resolve().parents[2];spec=importlib.util.spec_from_file_location('png',base/'tools/compare_captures.py')
mod=importlib.util.module_from_spec(spec);sys.dont_write_bytecode=True;spec.loader.exec_module(mod)
report={'stages':json.loads((root/'out/stages.json').read_text()),'materials':{}}
rows=[]
for c in ('cut29','cut36'):
    r=root/c;report['materials'][c]=json.loads((r/'comparison.json').read_text())
    panels=[]
    for api in ('metal','d3d'):
        def pixels(name):return [v for v, in struct.iter_unpack('<f',(r/f'{api}-{name}-1.bin').read_bytes())]
        a,s=pixels('CSAmbient'),pixels('CSShadow')
        panels.append([bytes([46,192,176] if s[i] else [255,174,64] if a[i] else [17,25,40]) for i in range(64*36)])
    for y in range(36):rows.extend([b''.join(pixels[y*64+x]*4 for pixels in panels for x in range(64))]*4)
(target/'comparison.json').write_text(json.dumps(report,indent=2)+'\n')
mod.write_png(target/'ray-coverage.png',512,288,rows)
