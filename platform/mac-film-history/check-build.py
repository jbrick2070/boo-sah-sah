#!/usr/bin/env python3
import hashlib,json,pathlib,sys
here=pathlib.Path(__file__).resolve().parent;root=here.parent.parent;build=pathlib.Path(sys.argv[1]);m=json.loads((build/'translation.json').read_text())
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
inputs=[here/'stages.json']+[p for p in (root/'assets/shaders').iterdir() if p.suffix in {'.h','.hlsl','.hlsli'}]
if m['inputs']!={p.name:sha(p) for p in inputs} or m['metallib']!=sha(build/'history.metallib') or m['bindings']!=sha(build/'bindings.json'):raise SystemExit('Translated history build or source changed; regenerate first')
pathlib.Path(sys.argv[2]).write_text(json.dumps({p.name:sha(p) for p in inputs[1:]},indent=2))
print('PASS translated Metal library and source hashes')
