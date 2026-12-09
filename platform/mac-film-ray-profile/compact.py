#!/usr/bin/env python3
import csv,json,statistics,math,sys,hashlib,shutil
from pathlib import Path
paired,identity,packet,out=map(Path,sys.argv[1:]);out.mkdir(parents=True,exist_ok=True)
def q(x):return sorted(x)[math.ceil(len(x)*.95)-1]
def wr(name,rows):
 with (out/name).open('w',newline='') as f:
  w=csv.DictWriter(f,fieldnames=rows[0]);w.writeheader();w.writerows(rows)
def rnd(x):return round(x,4)
stages=[];rows=[];groups=[];mrt=[]
for d in sorted(paired.glob('stage-*.json')):
 _,height,sec,i,mode=d.stem.split('-');v=json.loads(d.read_text())
 for j,z in enumerate(v['stages']):
  assert z['valid'] and z['ms']>=0 and z['ms']<=v['gpuMS']+1
  stages.append(dict(h=height,sec=sec,i=i,variant=mode,seq=j,label=z['stage'],command_ms=rnd(v['gpuMS']),span_ms=rnd(z['ms']),vertex_ms=rnd(z['vertexMS']),fragment_ms=rnd(z['fragmentMS'])))
for name,rd in [('current',paired),('shared',identity)]:
 rr=[json.loads(s) for s in (rd/'frames.jsonl').read_text().splitlines()]
 for r in rr:
  assert r['marker']==1 and r['variantUsed'] and r['flags']==0x01099010 and r['originalMS']>0 and r['variantMS']>0
  keep=['w','h','sec','i','frame','originalMS','variantMS','flags','marker','variantUsed','diffBytes','sumDifference','maxDifference','originalHash','variantHash']
  rows.append(dict(run=name,**{k:r[k] for k in keep},repeatExact=r.get('originalRepeatExact','')))
 assert len(rr)==64
 for h in (360,1440):
  for sec in (154,250):
   b=[r for r in rr if r['sec']==sec and r['h']==h];assert len(b)==16
   groups.append(dict(run=name,h=h,sec=sec,n=len(b),original_p50=rnd(statistics.median(r['originalMS'] for r in b)),original_p95=rnd(q([r['originalMS'] for r in b])),variant_p50=rnd(statistics.median(r['variantMS'] for r in b)),variant_p95=rnd(q([r['variantMS'] for r in b])),final_exact=sum(r['diffBytes']==0 for r in b),changed_bytes=sum(r['diffBytes'] for r in b),max_abs_byte=max(r['maxDifference'] for r in b),sum_abs_byte=sum(r['sumDifference'] for r in b),original_repeat_exact=sum(r.get('originalRepeatExact',False) for r in b) if name=='shared' else ''))
 for sec in (154,250):
  a,b=[rd/f'360-{sec}-8-{m}' for m in ('original','variant')]
  for f in sorted(a.glob('metal-*')):
   x,y=f.read_bytes(),(b/f.name).read_bytes()
   assert len(x)==len(y)
   mrt.append(dict(run=name,sec=sec,target=f.name,bytes=len(x),changed_bytes=sum(i!=j for i,j in zip(x,y)),original_sha256=hashlib.sha256(x).hexdigest(),variant_sha256=hashlib.sha256(y).hexdigest()))
wr('stages.csv',stages);wr('frames.csv',rows);wr('groups.csv',groups);wr('guide-equality.csv',mrt)
(out/'packet.json').write_text(json.dumps({'meta':json.loads((packet/'meta.json').read_text()),'files':{f.name:{'bytes':f.stat().st_size,'sha256':hashlib.sha256(f.read_bytes()).hexdigest()} for f in sorted(packet.iterdir())}},indent=2)+'\n')
for f in identity.glob('input-1440-*.jpg'):shutil.copy2(f,out/f.name)
print(json.dumps(groups,indent=1))
