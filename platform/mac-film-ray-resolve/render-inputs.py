"""Build three original split/unsplit frame pairs; no changes to the film shaders."""
from pathlib import Path
import struct,sys,json,hashlib
work,ray,raster=map(Path,sys.argv[1:])
home=Path(__file__).resolve().parent
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
provenance=json.loads((ray/'provenance.json').read_text(encoding='utf-8-sig'))
for f in (home.parent.parent/'assets/shaders').iterdir():
    if f.suffix in {'.h','.hlsli','.hlsl'} and sha(f)!=provenance['inputs'].get(f.name):raise ValueError('Ray source hash mismatch '+f.name)
if sha(ray/'PSRay.dxil')!=provenance['outputs']['PSRay.dxil']:raise ValueError('Ray DXIL mismatch')
used=[ray/'PSRay.dxil',ray/'PSRay.metallib',ray/'slots.json',raster/'raster.metallib',raster/'metal-bindings.json',
      *sorted(raster.glob('orchid-*.bin'))]
(work/'source.json').write_text(json.dumps({f.name:sha(f) for f in used}|{'m2_mesh.hlsl':provenance['inputs']['m2_mesh.hlsl']}))
s=(home.parent/'mac-film-ray-frame/metal.mm').read_text()
def patch(a,b):
    global s
    assert s.count(a)==1,a
    s=s.replace(a,b)
patch('#include "../mac-film-shader-batch/mesh-fixture.mm"', '#include "mesh-fixture.mm"')
patch('scene.flags|=16;', '/* input carries split bit */')
patch('for(int mode:{0,1}){','for(int mode:{0}){')
# Inspect the full-screen branch rather than trusting the lambda parameter name.
import re
m=re.search(r'auto bind=\[&\]\(bool (\w+)\).*?if\((!?)\1\)\{\[en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3\];return;\}',s,re.S)
assert m,'changed sky draw'
patch('bind(false);bind(true);', 'bind(true);' if m[2]=='!' else 'bind(false);')
patch('a.clearColor=MTLClearColorMake(0,0,0,0);','a.clearColor=MTLClearColorMake(0,0,0,j==5?std::bit_cast<uint32_t>(600000.f):0);')
(work/'frame.mm').write_text('#include <bit>\n'+s)
for seed in range(3):
 for split in (False,True):
    p=work/(('split' if split else 'full')+str(seed));p.mkdir()
    for n in ['vertices','indices','offsets','counts','instances']:
        f=raster/('orchid-'+n+'.bin');(p/f.name).symlink_to(f.resolve())
    v=bytearray((raster/'orchid-scene.bin').read_bytes());assert len(v)==160
    struct.pack_into('<I',v,76,1);struct.pack_into('<II',v,128,seed,(3<<15)|(1<<17)|(int(split)<<4))
    (p/'orchid-scene.bin').write_bytes(v)
