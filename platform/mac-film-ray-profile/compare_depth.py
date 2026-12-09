"""Count primary-only vs graph D32 ULP distances at pixels actually covered by source geometry."""
from collections import Counter
from pathlib import Path
import json, sys, struct, math, subprocess, tempfile
packet,primary,out=map(Path,sys.argv[1:]); m=json.loads((packet/'meta.json').read_text());w,h=m['width'],m['height']
src=struct.unpack('<%dI'%(w*h),primary.read_bytes());graph=struct.unpack('<%dI'%(w*h),(packet/'depth.r32').read_bytes())
rgba=list(struct.iter_unpack('<4e',(packet/'metal-0.rgba16f').read_bytes()));assert len(rgba)==w*h
counts=Counter(); bins={'written':Counter(),'missing':Counter()};panel=bytearray(3*w*h)
for i,(p,g,c) in enumerate(zip(src,graph,rgba)):
 if max(p,g)>0x3f800000:raise ValueError('View expects conventional finite [0,1] D32')
 written=c[3]>.5; seen=p<0x3f800000
 if written:counts['written']+=1
 if not seen:
  counts['written_without_primary' if written else 'outside_primary']+=1;continue
 counts['primary']+=1
 diff=p-g; sector='written' if written else 'missing';counts[sector+'_primary']+=1
 if diff<0:counts[sector+'_primary_nearer']+=1
 elif diff>0:counts[sector+'_graph_nearer']+=1
 else:counts[sector+'_equal']+=1
 v=abs(diff);cat='0' if v==0 else '1' if v==1 else '2-4' if v<=4 else '5-16' if v<=16 else '17-256' if v<=256 else '>256'
 bins[sector][cat]+=1
 palette={'0':(255,0,255),'1':(255,248,110),'2-4':(255,148,70),'5-16':(251,72,56),'17-256':(104,78,210),'>256':(32,88,198)}
 rgb=(185,185,185) if written else palette[cat]
 panel[i*3:i*3+3]=bytes(rgb)
out.mkdir(exist_ok=True,parents=True)
(out/'primary-depth.json').write_text(json.dumps({'width':w,'height':h,'counts':dict(counts),'absolute_ulps':{k:dict(v) for k,v in bins.items()}},indent=2)+'\n')
with tempfile.TemporaryDirectory() as td:
 p=Path(td)/'bands.ppm';p.write_bytes(f'P6\n{w} {h}\n255\n'.encode()+panel);subprocess.run(['cwebp','-quiet','-lossless',p,'-o',out/'m6-primary-depth.webp'],check=True)
print(dict(counts),bins)
