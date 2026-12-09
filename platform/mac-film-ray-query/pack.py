#!/usr/bin/env python3
"""Pack the preceding BMESH fixture, source BC7 slice and exact camera rays for both APIs."""
import pathlib,struct,shutil,sys,math,json,hashlib
src,assets,dst=map(pathlib.Path,sys.argv[1:]);dst.mkdir(parents=True,exist_ok=True)
for name in ('vertices','indices','instances','offsets','counts','scene'):
    shutil.copyfile(src/('orchid-'+name+'.bin'),dst/(name+'.bin'))
scene=struct.unpack('<40f',(dst/'scene.bin').read_bytes())
packet=(dst/'instances.bin').read_bytes();assert len(packet)==112
mat=struct.unpack_from('<I',packet,100)[0];assert mat in (29,36)
m=struct.unpack_from('<12f',packet); coords=[]
for row in struct.iter_unpack('<16f',(dst/'vertices.bin').read_bytes()):
    coords.append([sum(m[a*4+i]*row[i] for i in range(3))+m[a*4+3] for a in range(3)])
center=[(min(p[a] for p in coords)+max(p[a] for p in coords))*.5 for a in range(3)]
eye=scene[:3];limit=max(1.,2.5*math.dist(center,eye))
raw=bytearray(); w,h=64,36
for y in range(h):
    for x in range(w):
        px=(2*(x+.5)/w-1)*scene[7]*math.tan(scene[3]*.5);py=(1-2*(y+.5)/h)*math.tan(scene[3]*.5)
        d=[scene[12+i]+scene[4+i]*px+scene[8+i]*py for i in range(3)];l=math.hypot(*d)
        raw+=struct.pack('<8f',*eye,limit,*(v/l for v in d),0)
(dst/'rays.bin').write_bytes(raw)
tex=(assets/'textures/pbr_albedo_alpha.btex').read_bytes()
fmt,tw,th,arr,mips=struct.unpack_from('<5I',tex,16);assert fmt==99 and mat<arr
levels=[]
for mip in range(mips):
    mw,mh=max(1,tw>>mip),max(1,th>>mip);levels.append(16*max(1,(mw+3)//4)*max(1,(mh+3)//4))
per=sum(levels);assert 64+arr*per==len(tex)
(dst/'slice.bin').write_bytes(struct.pack('<5I',tw,th,arr,mips,mat)+tex[64+mat*per:64+(mat+1)*per])
(dst/'inputs.json').write_text(json.dumps({'material':mat,'rays':w*h,'triangles':len((dst/'indices.bin').read_bytes())//12,
    'source_albedo_sha256':hashlib.sha256(tex).hexdigest(),'max_distance':limit},indent=2)+'\n')
