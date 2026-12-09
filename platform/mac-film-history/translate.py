#!/usr/bin/env python3
"""Verify source provenance and translate the four source history stages to Metal."""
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
 expected=16 if name=="PSDeterministicResolve" else 0
 if sum(u["block_size"] for u in ubos)!=expected:raise ValueError("History constant ABI size changed")
 if ubos:
  fields={v['name']:v['offset'] for v in reflection['types'][ubos[0]['type']]['members']}
  if fields!={'gResTexSize':0,'gResSpatialScale':8,'gResFlags':12}:raise ValueError("History constant fields changed")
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
expected={"VSAccum":{},"PSAccumBlend":{"accumSrc":["texture",0]},"PSAccumResolve":{"accumSrc":["texture",0]},"PSDeterministicResolve":{"DenoiseResolveCB":["buffer",0],"gResNormRough":["texture",0],"gResDiffRadHit":["texture",1],"gResSpecRadHit":["texture",2],"gResModViewZ":["texture",3]}}
if bindings!=expected:raise SystemExit('Native Metal binding ABI changed')
(build/'bindings.json').write_text(json.dumps(bindings,indent=2)+'\n')
subprocess.run(['xcrun','metallib',*objects,'-o',str(build/'history.metallib')],check=True)
(build/'translation.json').write_text(json.dumps({'inputs':provenance['inputs'],'metallib':sha(build/'history.metallib'),'bindings':sha(build/'bindings.json')},indent=2)+'\n')
print('PASS verified DXC source/binary hashes and translated four original history stages')
