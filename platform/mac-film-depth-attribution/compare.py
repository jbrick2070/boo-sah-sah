#!/usr/bin/env python3
"""Attribute previously observed missing source pixels to fallback category depths."""
from pathlib import Path
import argparse,collections,hashlib,json,struct
p=argparse.ArgumentParser();p.add_argument('capture',type=Path);p.add_argument('reference',type=Path);p.add_argument('packet',type=Path);a=p.parse_args();n=640*360
names=['orchid','cathedral','taipei','parcel','city','microbial','dawn']
def read(path):
 b=path.read_bytes()
 if len(b)!=n*4:raise ValueError(f'{path}: wrong size {len(b)}')
 return struct.unpack('<%dI'%n,b)
old=read(a.packet/'depth.r32');graph=read(a.capture/'graph-before-ray.r32')
if graph!=old:raise ValueError('Reproduced full graph depth differs from exact source packet; attribution is invalid')
primary=read(a.reference);fallback=read(a.capture/'fallback-all.r32');cats={name:read(a.capture/(name+'.r32')) for name in names}
m0=(a.packet/'metal-0.rgba16f').read_bytes()
if len(m0)!=n*8:raise ValueError('Metal coverage wrong length')
missing=[i for i,(x,y) in enumerate(zip(graph,primary)) if y<0x3f800000 and x<y and struct.unpack_from('<e',m0,i*8+6)[0]<=.5]
counts={name:collections.Counter() for name in names};no=[];matched=collections.Counter()
for i in missing:
 exact=[name for name in names if cats[name][i]==graph[i]]
 if not exact:no.append(i)
 else:matched[len(exact)]+=1
 for name in exact:
  gap=primary[i]-graph[i]
  bucket='1' if gap==1 else '2-4' if gap<=4 else '5-16' if gap<=16 else '17-256' if gap<=256 else '>256'
  counts[name][bucket]+=1;counts[name]['all']+=1
parts={}
for part in range(9):
 path=a.capture/f'taipei-part-{part}.r32'
 if path.exists():
  depth=read(path);matched_part=[i for i in missing if depth[i]==graph[i]]
  parts[str(part)]={'all':len(matched_part),'one_ulp':sum(primary[i]-graph[i]==1 for i in matched_part)}
report={'taipei_parts':parts,'method':'Category independently rendered D32 equals final graph D32 at source-covered, unshaded pixels. Counts may overlap on ties; not a proof of semantic duplication.', 'frame':7392000,'graph_depth_sha256':hashlib.sha256((a.capture/'graph-before-ray.r32').read_bytes()).hexdigest(),'reproduced_graph_depth_exact':True,'missing_source_pixels':len(missing),'fallback_all_equals_graph_on_missing':sum(fallback[i]==graph[i] for i in missing),'at_least_one_category_equal':len(missing)-len(no),'no_category_equal':len(no),'category_match_cardinality':dict(matched),'categories':{name:dict(counts[name]) for name in names}}
print(json.dumps(report,indent=2))
