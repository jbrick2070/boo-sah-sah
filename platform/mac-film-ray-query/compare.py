#!/usr/bin/env python3
import json,math,pathlib,struct,sys
root=pathlib.Path(sys.argv[1]);stats=json.loads((root/'inputs.json').read_text());n=stats['rays']
def check(x,msg):
    if not x:raise ValueError(msg)
def load(api,shader,mask):
    b=(root/f'{api}-{shader}-{mask}.bin').read_bytes();check(len(b)==4*n,'length')
    a=[v for v, in struct.iter_unpack('<f',b)];check(all(math.isfinite(v) and 0<=v<=1 for v in a),'invalid result');return a
data={}
for api in ['metal','d3d']:
    a,s=(load(api,shader,1) for shader in ['CSAmbient','CSShadow'])
    check(set(s)=={0.,1.},'shadow is not binary');check(all(v==0 for shader in ['CSAmbient','CSShadow'] for v in load(api,shader,2)),'mask leakage')
    raw={i for i,v in enumerate(a) if v>0}; shadow={i for i,v in enumerate(s) if v>0}
    check(len(shadow)>20 and shadow<raw,'No source alpha rejection or unexpected hit')
    data[api]=(raw,shadow,a);stats[api]={'geometry_hits':len(raw),'shadow_hits':len(shadow),'alpha_rejected':len(raw-shadow),'wrong_mask_hits':0}
am,sm,vm=data['metal'];aw,sw,vw=data['d3d'];common=sorted(am&aw)
oracle=load('cpu','CSAmbient',1);cpu={i for i,v in enumerate(oracle) if v>0}
stats['cpu_geometry_hits']=len(cpu)
for api,(hits,_,values) in data.items():
    stats[api]['cpu_hit_disagreement']=len(cpu^hits)
    common_cpu=cpu&hits;stats[api]['cpu_ambient_error_max']=max(abs(oracle[i]-values[i]) for i in common_cpu)
    check(len(cpu^hits)<=1 and stats[api]['cpu_ambient_error_max']<.00002,'CPU traversal disagreement')
errs=sorted(abs(vm[i]-vw[i]) for i in common)
stats.update(geometry_disagreement=len(am^aw),shadow_disagreement=len(sm^sw),ambient_error_mean=sum(errs)/len(errs),ambient_error_max=max(errs))
print(json.dumps(stats,indent=2));(root/'comparison.json').write_text(json.dumps(stats,indent=2)+'\n')
check(len(am^aw)<=1 and len(sm^sw)<=1,'cross-device hit mismatch');check(max(errs)<.0001,'cross-device ambient distance mismatch')
