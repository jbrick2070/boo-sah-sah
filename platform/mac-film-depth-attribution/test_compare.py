#!/usr/bin/env python3
"""Verify overlap counts, ULP buckets, ties and exact-frame rejection."""
import json,struct,subprocess,sys,tempfile
from pathlib import Path
compare=Path(__file__).resolve().parent/'compare.py';n=640*360;far=0x3f800000
with tempfile.TemporaryDirectory() as t:
 root=Path(t);cap=root/'capture';packet=root/'packet';cap.mkdir();packet.mkdir()
 def depth(path,values):path.write_bytes(struct.pack('<%dI'%n,*values))
 graph=[far]*n;primary=[far]*n
 # Three missing source pixels: one 1-ULP tie, one 3-ULP single match,
 # one large unmatched depth. A fourth is already source-shaded.
 for i in range(4):graph[i]=0x3f000000
 primary[:4]=[graph[0]+1,graph[1]+3,graph[2]+300,graph[3]]
 for name in ('depth.r32',):depth(packet/name,graph)
 depth(root/'primary.r32',primary);depth(cap/'graph-before-ray.r32',graph)
 fallback=[far]*n;fallback[:3]=graph[:3];depth(cap/'fallback-all.r32',fallback)
 for name in ('orchid','cathedral','taipei','parcel','city','microbial','dawn'):
  a=[far]*n
  if name=='orchid':a[0]=graph[0]
  if name=='cathedral':a[0]=graph[0];a[1]=graph[1]
  depth(cap/(name+'.r32'),a)
 (packet/'metal-0.rgba16f').write_bytes(bytes(n*8))
 args=[sys.executable,str(compare),str(cap),str(root/'primary.r32'),str(packet)]
 result=json.loads(subprocess.check_output(args))
 assert result['missing_source_pixels']==3 and result['no_category_equal']==1
 assert result['category_match_cardinality']=={'2':1,'1':1}
 assert result['categories']['cathedral']=={'1':1,'all':2,'2-4':1}
 graph[5]-=1;depth(cap/'graph-before-ray.r32',graph)
 assert subprocess.run(args,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode!=0
print('Attribution buckets, ties, uncovered pixels and mismatched-frame rejection passed.')
