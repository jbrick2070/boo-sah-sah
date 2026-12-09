"""Keep original/native hashes, exact per-frame differences, MRT and GPU timings; discard raw assets."""
import csv, hashlib, json, math, shutil, statistics, sys, struct, collections
from pathlib import Path
src,paired,out=map(Path,sys.argv[1:]);out.mkdir(exist_ok=True,parents=True)
def csvfile(p,rows):
 with p.open('w',newline='') as f:
  w=csv.DictWriter(f,fieldnames=rows[0]);w.writeheader();w.writerows(rows)
def p95(values):return sorted(values)[math.ceil(len(values)*.95)-1]
def guide(rd):
 rows=[]
 for sec in [154,250]:
  a=rd/f'360-{sec}-8-original';b=rd/f'360-{sec}-8-variant'
  for f in sorted(a.glob('metal-*')):
   x=f.read_bytes();y=(b/f.name).read_bytes();assert len(x)==len(y)
   word=4 if f.name.endswith('32u') else 2;px=word*4
   diffs=sum(1 for i in range(0,len(x),px) if x[i:i+px]!=y[i:i+px]);row=dict(sec=sec,target=f.name,differentPixels=diffs,bytes=len(x),originalHash=hashlib.sha256(x).hexdigest(),nativeHash=hashlib.sha256(y).hexdigest())
   if word==2:
    xx=struct.iter_unpack('<e',x);yy=struct.iter_unpack('<e',y);absolute=[abs(a[0]-b[0]) for a,b in zip(xx,yy)];assert all(map(math.isfinite,absolute))
    row.update(maxAbsolute=max(absolute),p99Absolute=sorted(absolute)[math.ceil(len(absolute)*.99)-1])
   else:row.update(maxAbsolute='',p99Absolute='')
   rows.append(row)
 return rows
g=[];m=[];fr=[];stage=[]
for tag,rd in [('shared',src),('current',paired)]:
 r=[json.loads(t) for t in (rd/'frames.jsonl').read_text().splitlines()];assert len(r)==64
 for x in r:
  assert x['marker']==1 and x['variantUsed'] and x['flags']==0x01099010 and min(x['originalQueries'],x['nativeQueries'])>0
  fr.append(dict(run=tag,**{k:x[k] for k in 'h sec frame flags marker originalQueries nativeQueries originalMS variantMS diffBytes sumDifference maxDifference originalHash variantHash'.split()},originalRepeatExact=x.get('originalRepeatExact',''),originalReferenceQueries=x.get('originalReferenceQueries','')))
 for h in [360,1440]:
  for sec in [154,250]:
   z=[x for x in r if x['h']==h and x['sec']==sec];assert len(z)==16
   def stat(k,fn):return round(fn([x[k] for x in z]),3)
   g.append(dict(run=tag,h=h,sec=sec,n=len(z),originalMedianMS=stat('originalMS',statistics.median),nativeMedianMS=stat('variantMS',statistics.median),originalP95MS=stat('originalMS',p95),nativeP95MS=stat('variantMS',p95),exact=sum(x['diffBytes']==0 for x in z),originalRepeatExact=sum(x.get('originalRepeatExact',False) for x in z) if tag=='shared' else '',changedBytes=sum(x['diffBytes'] for x in z),maxByte=max(x['maxDifference'] for x in z),absoluteSum=sum(x['sumDifference'] for x in z),matchingQueryCounts=sum(x['originalQueries']==x['nativeQueries'] for x in z),maxQueryDelta=max(abs(x['originalQueries']-x['nativeQueries']) for x in z)))
 m.extend(dict(run=tag,**x) for x in guide(rd))
 for f in sorted(rd.glob('stage-*.json')):
  _,h,sec,frame,mode=f.stem.split('-');p=json.loads(f.read_text());rays=[z for z in p['stages'] if z['stage']=='original.ray'];assert len(rays)==1
  z=rays[0];assert z['valid'] and z['fragmentMS']>0 and z['fragmentMS']<=p['gpuMS']+1
  stage.append(dict(h=h,sec=sec,i=frame,variant=mode,fragmentMS=z['fragmentMS'],vertexMS=z['vertexMS'],commandMS=p['gpuMS']))
images={};imageIndex={}
for f in sorted(src.glob('input-1440-*.jpg')):
 digest=hashlib.sha256(f.read_bytes()).hexdigest()
 if digest not in images:shutil.copy(f,out/f.name);images[digest]=f.name
 imageIndex[f.name]={'sha256':digest,'stored':images[digest]}
(out/'previews.json').write_text(json.dumps(imageIndex,indent=2)+'\n')
for file,rows in [('groups.csv',g),('frames.csv',fr),('guides.csv',m),('stages.csv',stage)]:csvfile(out/file,rows)
print(*g,sep='\n')
