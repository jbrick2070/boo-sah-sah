#!/usr/bin/env python3
"""Check coverage, exact depth and common-pixel-only metrics without a GPU."""
import json,struct,subprocess,sys,tempfile
from pathlib import Path
here=Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as t:
 root=Path(t);packet=root/'packet';out=root/'out';packet.mkdir();out.mkdir();(packet/'meta.json').write_text(json.dumps({'width':3,'height':1}))
 def pix(values):return b''.join(struct.pack('<4e',*v) for v in values)
 # Pixel 0 both, pixel 1 Metal only, pixel 2 D3D only.
 m=pix([(1,2,3,1),(50,60,70,1),(0,0,0,0)]);d=pix([(1.5,2,3,1),(0,0,0,0),(80,90,100,1)])
 for slot in (0,2,3,4):
  (packet/f'metal-{slot}.rgba16f').write_bytes(m);(out/f'd3d-{slot}.bin').write_bytes(d)
 (packet/'metal-5.rgba32u').write_bytes(bytes(3*16));(out/'d3d-5.bin').write_bytes(bytes(3*16))
 depth=bytes(range(12));(packet/'depth.r32').write_bytes(depth);(out/'d3d-8.bin').write_bytes(depth)
 report=json.loads(subprocess.check_output([sys.executable,str(here/'compare.py'),str(packet),str(out)]))
 assert report['coverage']=={'total':3,'metal':2,'d3d':2,'common':1,'metal_only':1,'d3d_only':1}
 assert report['depth_readback_identical'] is True
 stats=report['targets']['0']['finite_abs_difference'];assert stats['samples']==4 and stats['max_abs']==.5 and stats['mean_abs']==.125
 (out/'d3d-8.bin').write_bytes(bytes(12));report=json.loads(subprocess.check_output([sys.executable,str(here/'compare.py'),str(packet),str(out)]));assert report['depth_readback_identical'] is False
print('Coverage, common-pixel metrics and exact-depth checks passed.')
