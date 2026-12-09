#!/usr/bin/env python3
"""Adapt the existing native framebuffer runners. The upstream shader is unchanged."""
import hashlib,json,pathlib,struct,subprocess,sys
here=pathlib.Path(__file__).resolve().parent; base=here.parent/'mac-film-ray-frame'; root=here.parents[1]
work,ray,raster=map(pathlib.Path,sys.argv[1:])
def patch(s,a,b):
 if s.count(a)!=1:raise ValueError('Changed framebuffer capture anchor: '+a)
 return s.replace(a,b)
def digest(p):return hashlib.sha256(p.read_bytes()).hexdigest()
p=json.loads((ray/'provenance.json').read_text(encoding='utf-8-sig'))
for f in (root/'assets/shaders').iterdir():
 if f.suffix in ('.h','.hlsli','.hlsl') and digest(f)!=p['inputs'].get(f.name):raise ValueError('Changed HLSL '+f.name)
for name in ('PSRay','PSRayCutout','PSRaySky'):
 if digest(ray/(name+'.dxil'))!=p['outputs'][name+'.dxil']:raise ValueError('Changed DXIL '+name)
(work/'texture-hashes.json').write_text(json.dumps({f.name:digest(f) for f in (root/'assets/textures').glob('*.btex')}))
stages=[('off',0,0,0),('low',1,0,0),('medium',2,0,0),('high',3,0,0),('temporal0',3,1,0),('temporal1',3,1,1),('replay',3,1,0),('offmiss',0,0,0),('highmiss',3,0,0),('cutoff',0,0,0),('cuthigh',3,0,0)]
for name,lev,temporal,seed in stages:
 cut=name.startswith('cut');pkt=raster/'cut29' if cut else raster
 target=work/name;target.mkdir()
 for stem in ['vertices','indices','offsets','counts','instances']:
  f=pkt/('orchid-'+stem+'.bin'); (target/f.name).symlink_to(f.resolve()) # local scratch only
 v=bytearray((pkt/'orchid-scene.bin').read_bytes());assert len(v)==160 and struct.unpack_from('<I',v,132)[0]==0
 struct.pack_into('<I',v,76,1) # canonical counter reporting
 struct.pack_into('<II',v,128,seed,(lev<<15)|(temporal<<17)|(1<<19))
 (target/'orchid-scene.bin').write_bytes(v)
 if cut:(target/'cut.tag').touch()
(work/'cases.txt').write_text('\n'.join(c[0] for c in stages)+'\n')
s=(base/'metal.mm').read_text()
s=patch(s,'#include "../mac-film-shader-batch/mesh-fixture.mm"','#include "mesh-fixture.mm"')
s=patch(s,'scene.flags|=16;', '/* compare the original unsplit beauty output */')
s=patch(s,'for(int mode:{0,1}){','for(int mode:{out.filename().string().ends_with("miss")?1:0}){')
s=patch(s,'std::string prefix=mode?"masked-metal-":"metal-";for(unsigned j=0;j<8;j++)','std::string prefix="metal-";save(out/"metal-counter.bin",(const uint8_t*)verified.contents,12);for(unsigned j:{0u,1u})')
(work/'path.mm').write_text(s)
subprocess.run([sys.executable,base/'prepare-d3d.py',work/'windows.cpp'],check=True)
s=(work/'windows.cpp').read_text()
s=patch(s,'uint32_t flags=word(scene,33)|16u;std::memcpy(scene.data()+132,&flags,4);','/* keep original unsplit beauty mode */')
s=patch(s,'std::vector<UINT> readSlots = {0u,1u,2u,3u,4u,5u,6u,7u,8u};','std::vector<UINT> readSlots = {0u,1u,8u};')
s=patch(s,'ck(cmd->Close(), "close");','auto counterRead=resource(buffer(12),D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);transition(counter,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,D3D12_RESOURCE_STATE_COPY_SOURCE);cmd->CopyBufferRegion(counterRead.Get(),0,counter.Get(),0,12);ck(cmd->Close(), "close");')
s=patch(s,'const char *filenames[]','{void*p=nullptr;ck(counterRead->Map(0,nullptr,&p),"fenced counter");std::ofstream cf("d3d-counter.bin",std::ios::binary);cf.write((const char*)p,12);must(bool(cf),"counter");counterRead->Unmap(0,nullptr);}\n        const char *filenames[]')
s=patch(s,'(mode=="masked" ? "masked-d3d-" : "d3d-")','std::string("d3d-")')
(work/'windows.cpp').write_text(s)
