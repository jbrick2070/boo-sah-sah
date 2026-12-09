#!/usr/bin/env python3
"""Verify source provenance and translate the five source post stages to Metal."""
import hashlib,json,pathlib,re,subprocess,sys
here=pathlib.Path(__file__).resolve().parent; root=here.parent.parent
spv=pathlib.Path(sys.argv[1]); build=pathlib.Path(sys.argv[2]);build.mkdir(parents=True,exist_ok=True)
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
stages=json.loads((here/'stages.json').read_text())
provenance=json.loads((spv/'provenance.json').read_text(encoding='utf-8-sig'))
sources=[here/'stages.json']+[p for p in (root/'assets/shaders').iterdir() if p.suffix in {'.h','.hlsl','.hlsli'}]
if provenance['inputs']!={p.name:sha(p) for p in sources}:raise SystemExit('source or manifest hash mismatch')
bindings={}; objects=[]
for stage in stages:
 name=stage['entry']; source=spv/(name+'.spv'); metal=build/(name+'.metal'); air=build/(name+'.air')
 if sha(source)!=provenance['outputs'][source.name]:raise SystemExit('SPIR-V hash mismatch: '+name)
 reflection=json.loads(subprocess.check_output(['spirv-cross',str(source),'--reflect']))
 groups=('ubos','ssbos','separate_images','separate_samplers','images','textures')
 ubos=reflection.get("ubos",[])
 expected=0 if name=="VSMain" else (32 if name.startswith("PSBloom") else 112)
 if sum(u["block_size"] for u in ubos)!=expected:raise SystemExit("Post constant ABI size mismatch: "+name)
 if ubos:
  fields={v['name']:v['offset'] for v in reflection['types'][ubos[0]['type']]['members']}
  prefix=['gSrcTexelSize','gBloomThreshold','gBloomRadiusScale'] if name.startswith('PSBloom') else ['gCanvasInvSize','gAudioKick','gVignetteStrength']
  expectedFields=dict(zip(prefix,[0,8,12]));expectedFields.update(dict(zip(['gIsFirstDownsample','gDitherSeed','gPreExposure','gBloomIntensity'],[16,20,24,28])))
  if expected==112:expectedFields.update(dict(zip(['gFocusDistance','gFocusWeight','gAnamorphicWeight','gPostPadding','gGrade0','gGrade1','gGrade2','gGrade3'],[32,36,40,44,48,64,80,96])))
  if fields!=expectedFields:raise SystemExit('Post constant member ABI mismatch: '+name)
 pairs=[(r['set'],r['binding']) for g in groups for r in reflection.get(g,[])]
 if len(pairs)!=len(set(pairs)):raise SystemExit('binding collision: '+name)
 (build/(name+'.reflect.json')).write_text(json.dumps(reflection,indent=2)+'\n')
 subprocess.run(['spirv-cross',str(source),'--msl','--msl-version','30000','--output',str(metal)],check=True)
 signature=next(line for line in metal.read_text().splitlines() if re.search(r'\b(?:vertex|fragment)\b.*\b'+name+r'\(',line))
 native=re.findall(r'\b(\w+)\s*\[\[(buffer|texture|sampler)\((\d+)\)\]\]',signature)
 slots={(t,int(i)) for _,t,i in native}
 if len(slots)!=len(native):raise SystemExit('Metal slot collision: '+name)
 actual={r['name'].removeprefix('type.') for g in groups for r in reflection.get(g,[])}
 if set(n for n,_,_ in native)!=actual:raise SystemExit('Metal reflection mismatch: '+name)
 bindings[name]={n:[t,int(i)] for n,t,i in native}
 subprocess.run(['xcrun','metal','-std=metal3.0','-c',str(metal),'-o',str(air)],check=True);objects.append(str(air))
expected={"VSMain":{},"PSBloomDownsample":{"M1PostCB":["buffer",0],"gSrcTex":["texture",0],"gLinearClamp":["sampler",0]},"PSBloomUpsample":{"M1PostCB":["buffer",0],"gSrcTex":["texture",0],"gLinearClamp":["sampler",0]},"VSCompositeCanvas":{"M1PostCB":["buffer",0],"gSceneDistTex":["texture",0]},"PSCompositeCanvas":{"M1PostCB":["buffer",0],"gSceneHdrTex":["texture",0],"gBloomMip0":["texture",1],"gDofDistTex":["texture",2],"gBloomHaloA":["texture",3],"gBloomHaloB":["texture",4],"gLinearClamp":["sampler",0]}}
if bindings!=expected:raise SystemExit('Native Metal binding ABI changed')
(build/'bindings.json').write_text(json.dumps(bindings,indent=2)+'\n')
subprocess.run(['xcrun','metallib',*objects,'-o',str(build/'post.metallib')],check=True)
(build/'translation.json').write_text(json.dumps({'inputs':provenance['inputs'],'metallib':sha(build/'post.metallib'),'bindings':sha(build/'bindings.json')},indent=2)+'\n')
print('PASS verified DXC source/binary hashes and translated five original post stages')
