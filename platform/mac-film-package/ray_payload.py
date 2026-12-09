"""Only the original opaque receiver stage is consumed by the optional player."""
import json

RAY_FILES = ('PSRay.metallib', 'slots.json')

def validate(directory):
    files = [directory / name for name in RAY_FILES]
    for file in files:
        if file.is_symlink() or not file.is_file():
            raise ValueError('Missing or linked ray shader file: ' + str(file))
    with files[0].open('rb') as f:
        if f.read(4) != b'MTLB': raise ValueError('Invalid ray Metal library header')
    expected = {}
    for kind,names in [
            ('buffer','Scene Draw sceneInstances meshFirstIndices vertices indices scene verified gCityLights gCityLightCells'),
            ('texture','tensorField gAlbedoAlphaTex gNormalTex gOrmtTex gEnvHdrTex roomFaces gMsGgxLut gLocalProbes'),
            ('sampler','linearClamp anisoWrap equirectSampler linearWrap')]:
        expected.update({name:[kind,slot] for slot,name in enumerate(names.split())})
    document = json.loads(files[1].read_text())
    if not isinstance(document,dict): raise ValueError('Unexpected ray reflection document')
    slots = document.get('PSRay')
    if slots != expected or any(type(pair[1]) is not int for pair in slots.values()):
        raise ValueError('Unexpected original ray reflection ABI')
    return list(zip(RAY_FILES,files))
