"""Validate the original spatial/accumulation shader batch before installing its spatial player path."""
import hashlib,json,pathlib
FILES=('history.metallib','bindings.json','translation.json')
HERE=pathlib.Path(__file__).resolve().parent

def validate(directory):
    files=[directory/n for n in FILES]
    if directory.is_symlink() or any(p.is_symlink() or not p.is_file() for p in files):
        raise ValueError('Missing or linked resolve shader resource')
    binary=files[0].read_bytes()
    if not binary.startswith(b'MTLB'):raise ValueError('Invalid resolve Metal library header')
    m=json.loads(files[2].read_bytes())
    sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
    source=HERE.parent.parent/'assets/shaders'
    inputs=[HERE.parent/'mac-film-history/stages.json']+[p for p in source.iterdir() if p.suffix in {'.h','.hlsli','.hlsl'}]
    if not isinstance(m,dict) or m.get('inputs')!={p.name:sha(p) for p in inputs} or m.get('metallib')!=hashlib.sha256(binary).hexdigest() or m.get('bindings')!=sha(files[1]):
        raise ValueError('Resolve translation/source digest mismatch')
    expected={'VSAccum':{},'PSAccumBlend':{'accumSrc':['texture',0]},'PSAccumResolve':{'accumSrc':['texture',0]},
              'PSDeterministicResolve':{'DenoiseResolveCB':['buffer',0],'gResNormRough':['texture',0],'gResDiffRadHit':['texture',1],
                                        'gResSpecRadHit':['texture',2],'gResModViewZ':['texture',3]}}
    bindings=json.loads(files[1].read_bytes())
    if bindings!=expected or any(type(v[1]) is not int for stage in bindings.values() for v in stage.values()):
        raise ValueError('Unexpected original spatial resolve reflection ABI')
    return list(zip(FILES,files))
