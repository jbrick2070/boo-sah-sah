#!/usr/bin/env python3
"""Compact a finished source sweep and retain pass statuses and measured samples."""
import collections,csv,hashlib,json,math,shutil,statistics,sys
from pathlib import Path
raw,out=map(Path,sys.argv[1:3]);out.mkdir(parents=True,exist_ok=True)
def quant(xs,p): return round(sorted(xs)[math.ceil(p*len(xs))-1],3)
def write(path,rows):
    with path.open('w',newline='') as f:
        w=csv.DictWriter(f,fieldnames=list(rows[0]));w.writeheader();w.writerows(rows)
def span(xs): return [quant(xs,p) for p in (.5,.95,1)]
rows=[json.loads(s) for s in (raw/'frames.jsonl').read_text().splitlines()]
scenes=collections.defaultdict(list);states={};samples=[];images=[];summaries=[]
for r in rows:
    k=(r['width'],r['height'],r['mode'],r['cue']);scenes[k].append(r)
    # Orbital draws its dedicated fullscreen pass and skips the mesh block entirely.
    # At the measured revision the opaque status text can still describe the preceding cue.
    if r['status']['route']=='orbital':
        r['status']['reportedOpaque']=r['status']['opaque']
        r['status']['opaque']='Inactive: orbital fullscreen route does not execute the mesh block'
    state=json.dumps(r['status'],sort_keys=True)
    if state not in states: states[state]=len(states)
    samples.append(dict(w=r['width'],h=r['height'],mode=r['mode'],cue=r['cue'],phase=r['phase'],sample=r['frame'],gpu_ms=round(r['gpuMS'],4),cpu_encode_ms=round(r['encodeMS'],4),serial_ms=round(r['serialMS'],4),state_id=states[state]))
    if 'image' in r:images.append(dict(w=r['width'],h=r['height'],mode=r['mode'],cue=r['cue'],sample=r['frame'],image=r['image'],raw_bgra_sha256=r['rawBGRA256'],state_id=states[state]))
assert len(scenes)==40 and len(images)==40
for (w,h,mode,sec),allrows in sorted(scenes.items(),key=lambda e:(-e[0][0],e[0][2],e[0][3])):
    m=[r for r in allrows if r['phase']=='measure'];assert len(m)==24 and all(r['frame']==sec*48000+800*i for i,r in enumerate(m))
    statuses=[r['status'] for r in m];gpu=[r['gpuMS'] for r in m];wall=[r['serialMS'] for r in m];cpu=[r['encodeMS'] for r in m]
    cold=[r for r in allrows if r['phase'] in ('seek','cold')]
    data=dict(w=w,h=h,mode=mode,cue=sec,n=len(m),gpu_p50=span(gpu)[0],gpu_p95=span(gpu)[1],gpu_max=span(gpu)[2],cpu_p50=span(cpu)[0],cpu_p95=span(cpu)[1],serial_p50=span(wall)[0],serial_p95=span(wall)[1],serial_max=span(wall)[2],gpu_under_budget=sum(t<=1000/60 for t in gpu),serial_under_budget=sum(t<=1000/60 for t in wall),ray=sum(bool(s['rayEncoded']) for s in statuses),four_path=sum(s['pathMarker']==1 for s in statuses),spatial=sum(bool(s['spatial']) for s in statuses),neural_director=sum(bool(s['model']) for s in statuses),siren=sum('SIREN' in s['tensor'] for s in statuses),practical=sum('practical lights active' in s['opaque'] for s in statuses),cold_frames=len(cold),seek_wall=round(cold[0]['serialMS'],3),first_state=states[json.dumps(statuses[0],sort_keys=True)])
    summaries.append(data)
write(out/'groups.csv',summaries);write(out/'frames.csv',samples);write(out/'images.csv',images)
(out/'states.json').write_text(json.dumps([json.loads(s) for s in states],separators=(',',':'))+'\n')
shutil.copy2(raw/'provenance.json',out/'provenance.json')
for p in raw.glob('*-native.jpg'): shutil.copy2(p,out/p.name)
print('Groups',len(summaries),'measured frames',sum(r['n'] for r in summaries),'status variants',len(states))
