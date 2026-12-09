#!/usr/bin/env python3
"""Validate provenance and ABI, build a native Metal library and run the offscreen fixture."""
import argparse, hashlib, json, pathlib, re, subprocess
here = pathlib.Path(__file__).resolve().parent
root = here.parent.parent

def check(ok, message):
    if not ok:
        raise ValueError(message)

def run(*args):
    subprocess.run([str(arg) for arg in args], check=True)

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def reflect(path):
    return json.loads(subprocess.check_output(['spirv-cross', path, '--reflect']))

scene = dict(eye=0,fov=12,right=16,aspect=28,up=32,time=44,forward=48,reveal=60,width=64,height=68,act=72,canonical=76,daylight=80,pulse=84,showFlags=88,moodAccent=92,moodBloom=96,moodLight=100,moodCut=104,audioPacked=108,sunOverrideDir=112,sunOverrideScale=124,accumFrame=128,interFlags=132,jitterNdc=136,courierLamp=144)
abi = {'type.Scene':(160,scene),'type.Draw':(20,dict(taipeiKit=0,instanceBase=16))}
groups = ('ubos','ssbos','separate_images','separate_samplers','images','textures','acceleration_structures')
def validate(j,entry):
    pairs = {}
    for group in groups:
        for resource in j.get(group,[]):
            key = resource['set'],resource['binding']
            check(key not in pairs, f'{entry} duplicated SPIR-V binding {key}')
            pairs[key] = resource['name']
            if resource['name'] in abi:
                size, expected = abi[resource['name']]
                fields = {m['name']:m['offset'] for m in j['types'][resource['type']]['members']}
                check(resource['block_size']==size and fields==expected,f'{entry} constant-buffer ABI drift: {fields}')
    if entry in ('PSSky','PSMain'):
        check({(a['location'],a['type']) for a in j['outputs']} == {(0,'vec4'),(1,'float'),(7,'float')},f'{entry} unexpected target layout')
    if entry=='PSDepthCutout':
        check(not j.get('outputs'),f'{entry} must write only depth')
    if entry=='PSMediaFacade':
        target=[(a['location'],a['type']) for a in j['outputs']]
        check(dict(target)=={0:'vec4',1:'float',2:'vec4',3:'vec4',4:'vec4',5:'uvec4',6:'vec4',7:'float'},f'{entry} facade target ABI drift')
    required = {'PSSky':{'type.Scene','tensorField','gEnvHdrTex'},'VSMain':{'type.Scene','type.Draw','sceneInstances','meshFirstIndices','vertices','indices'},'PSMain':{'type.Scene','type.Draw','gAlbedoAlphaTex','gNormalTex','gOrmtTex','gEnvHdrTex'}}
    check(required.get(entry,set()).issubset(pairs.values()),f'{entry} missing required bindings')
    return pairs

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('spirv',type=pathlib.Path,help='DXC output directory from compile.ps1')
    p.add_argument('build',type=pathlib.Path,help='separate generated output directory')
    args=p.parse_args()
    inputs=args.spirv.resolve(); build=args.build.resolve(); build.mkdir(exist_ok=True,parents=True)
    stages=json.loads((here/'stages.json').read_text())
    provenance=json.loads((inputs/'provenance.json').read_text(encoding='utf-8-sig'))
    source=root/'assets/shaders'
    source_files=[here/'stages.json']+[p for p in source.iterdir() if p.suffix in {'.h','.hlsl','.hlsli'}]
    check(provenance['inputs']=={p.name:sha(p) for p in source_files},'source or manifest hashes differ from DXC inputs')
    outputs={}; objects=[]
    for stage in stages:
        entry=stage['entry']; name=stage.get('name',entry)
        spv=inputs/(name+'.spv'); msl=build/(name+'.metal'); air=build/(name+'.air')
        check(sha(spv)==provenance['outputs'][spv.name],f'{name} SPIR-V hash differs')
        j=reflect(spv); validate(j,entry)
        (build/(name+'.reflect.json')).write_text(json.dumps(j,indent=2)+'\n')
        check(re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*',name), f'{name} is not a valid Metal entry name')
        check(name not in outputs,f'duplicate stage name: {name}')
        rename=[] if name==entry else ['--rename-entry-point',entry,name,j['entryPoints'][0]['mode']]
        run('spirv-cross',spv,'--msl','--msl-version','30000',*rename,'--output',msl)
        # SPIR-V descriptors can have distinct indices from final native Metal resource slots.
        signature=next(l for l in msl.read_text().splitlines() if re.search(r'\b(?:vertex|fragment|kernel)\b.*\b'+re.escape(name)+r'\(',l))
        bindings=re.findall(r'\b(\w+)\s*\[\[(buffer|texture|sampler)\((\d+)\)\]\]',signature)
        slots={(cls,int(i)) for _,cls,i in bindings}
        check(len(slots)==len(bindings), f'{name} duplicate MSL resource slot')
        outputs[name]={n:[cls,int(i)] for n,cls,i in bindings}
        source_names={e['name'].removeprefix('type.') for k in groups for e in j.get(k,[])}
        check(set(outputs[name])==source_names,f'{name} mapped resource names differ: {source_names.symmetric_difference(outputs[name])}')
        run('xcrun','metal','-std=metal3.0','-c',msl,'-o',air)
        objects.append(air)
    (build/'metal-bindings.json').write_text(json.dumps(outputs,indent=2)+'\n')
    run('xcrun','metallib',*objects,'-o',build/'raster.metallib')
    run('xcrun','metal','-c',root/'platform/mac-film-orbital/orbital.metal','-o',build/'reference.air')
    run('xcrun','metallib',build/'reference.air','-o',build/'reference.metallib')
    run('xcrun','swiftc','-O',here/'fixture.swift','-o',build/'fixture')
    run(build/'fixture',build)
    run('xcrun','clang++','-std=c++20','-O2','-ffp-contract=off','-fobjc-arc','-I'+str(root/'include'),here/'mesh-fixture.mm',
        root/'platform/mac-scene-evaluator/ScenePackets.cpp',root/'platform/mac-film-integration/Progress.cpp',
        *(root/name for name in ['src/render/bmesh.cpp','src/render/btex.cpp','src/render/m1_scene.cpp','src/render/city_modules.cpp','src/core/baked_physics.cpp']),
        '-Wl,-dead_strip','-framework','Metal','-framework','Foundation','-o',build/'mesh-fixture')
    run(build/'mesh-fixture',root/'assets',build)
    for material in ('29','36','facade0','facade1','facade2','glass','pane','canopy','crystal','police','policeInside'):
        run(build/'mesh-fixture',root/'assets',build,material)
if __name__=='__main__':
    main()
