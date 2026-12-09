#!/usr/bin/env python3
import pathlib,sys,subprocess,json,re,hashlib
out=pathlib.Path(sys.argv[1]); results={}
module=pathlib.Path(__file__).resolve().parent; root=module.parents[1]
provenance=json.loads((out/'provenance.json').read_text(encoding='utf-8-sig'))
sources={p.name:p for p in (root/'assets/shaders').iterdir() if p.suffix in ('.h','.hlsli','.hlsl')}
sources['fixture.hlsl']=module/'fixture.hlsl'
def digest(p):return hashlib.sha256(p.read_bytes()).hexdigest()
if provenance['inputs']!={k:digest(p) for k,p in sources.items()}:raise ValueError('DXC input hashes differ from checkout')
for name,h in provenance['outputs'].items():
    if pathlib.Path(name).name!=name or digest(out/name)!=h: raise ValueError('DXC artifact hash mismatch')
for name,entry in [('PSRay','PSMain'),('PSRayCutout','PSMain'),('PSRaySky','PSSky'),('CSAmbient','CSAmbient'),('CSShadow','CSShadow')]:
    spv=out/(name+'.spv');msl=out/(name+'.metal');air=out/(name+'.air')
    result={'DXIL':(out/(name+'.dxil')).is_file(),'SPIR-V':spv.is_file()};results[name]=result
    if not spv.is_file():continue
    for title,args in [('reflect',['spirv-cross',spv,'--reflect','--output',out/(name+'.json')]),
                       ('MSL',['spirv-cross',spv,'--msl','--msl-version','30000','--output',msl]),
                       ('Metal',['xcrun','metal','-std=metal3.0','-c',msl,'-o',air]),
                       ('metallib',['xcrun','metallib',air,'-o',out/(name+'.metallib')])]:
        r=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True);result[title]=r.returncode
        (out/(name+'.'+title+'.log')).write_text(r.stdout)
        if r.returncode:print(name,title,r.stdout[:800]);break
slots={}
for name,result in results.items():
    if result.get('metallib')!=0:continue
    signature=next(l for l in (out/(name+'.metal')).read_text().splitlines() if re.search(r'\b(kernel|fragment)\s+[\w:]+\s+\w+\(',l) and '[[buffer(' in l)
    entries=re.findall(r'(\w+) \[\[(buffer|texture|sampler)\((\d+)\)\]\]',signature)
    slots[name]={n:[k,int(v)] for n,k,v in entries}
    assert len({(k,i) for n,k,i in entries})==len(entries)
(out/'slots.json').write_text(json.dumps(slots,indent=2)+'\n')
print(json.dumps(results,indent=2));(out/'stages.json').write_text(json.dumps(results,indent=2)+'\n')
if not all(r.get('DXIL') and r.get('SPIR-V') and r.get('metallib')==0 for r in results.values()):raise RuntimeError('Ray shader conversion failed; see per-stage logs')
for n,s in slots.items():
    if s.get('scene',[''])[0]!='buffer':raise ValueError(n+' lost its acceleration structure')
