#!/usr/bin/env python3
"""Compare strict captured-depth and optional native-prepass outputs, by common coverage."""
import argparse, json, math, struct
from pathlib import Path

p=argparse.ArgumentParser();p.add_argument('packet',type=Path);p.add_argument('output',type=Path);p.add_argument('--prepass',action='store_true');a=p.parse_args()
meta=json.loads((a.packet/'meta.json').read_text());w,h=meta['width'],meta['height'];n=w*h
prefix='prepass-d3d-' if a.prepass else 'd3d-'
def read(path,size):
 b=path.read_bytes()
 if len(b)!=size:raise ValueError(f'{path}: expected {size}, got {len(b)}')
 return b
m0=read(a.packet/'metal-0.rgba16f',n*8);d0=read(a.output/(prefix+'0.bin'),n*8)
mc=[struct.unpack_from('<e',m0,i*8+6)[0]>.5 for i in range(n)]
dc=[struct.unpack_from('<e',d0,i*8+6)[0]>.5 for i in range(n)]
common=[i for i in range(n) if mc[i] and dc[i]]
coverage={'total':n,'metal':sum(mc),'d3d':sum(dc),'common':len(common),'metal_only':sum(x and not y for x,y in zip(mc,dc)),'d3d_only':sum(y and not x for x,y in zip(mc,dc))}
report={'meta':meta,'mode':'native D3D prepass diagnostic' if a.prepass else 'captured Metal D32, strict EQUAL and no depth writes','coverage':coverage,'comparison':'Only common covered pixels; scene contains original ray opaque and city draw subset, not whole-film parity.','targets':{}}
if not a.prepass:report['depth_readback_identical']=read(a.packet/'depth.r32',n*4)==read(a.output/(prefix+'8.bin'),n*4)
def stats(values):
 if not values:return {'samples':0}
 values.sort();k=len(values)
 return {'samples':k,'mean_abs':sum(values)/k,'p50_abs':values[(k-1)//2],'p95_abs':values[int((k-1)*.95)],'p99_abs':values[int((k-1)*.99)],'max_abs':values[-1]}
for slot in (0,2,3,4):
 m=read(a.packet/f'metal-{slot}.rgba16f',n*8);d=read(a.output/(prefix+str(slot)+'.bin'),n*8);diff=[];nonfinite=0
 for i in common:
  for x,y in zip(struct.unpack_from('<4e',m,i*8),struct.unpack_from('<4e',d,i*8)):
   if math.isfinite(x) and math.isfinite(y):diff.append(abs(x-y))
   else:nonfinite+=1
 report['targets'][str(slot)]={'finite_abs_difference':stats(diff),'nonfinite_pairs':nonfinite}
if common:
 m=read(a.packet/'metal-5.rgba32u',n*16);d=read(a.output/(prefix+'5.bin'),n*16);diff=[];depthdiff=[];flagdiff=0;nonfinite=0
 for i in common:
  x=list(struct.unpack_from('<4I',m,i*16));y=list(struct.unpack_from('<4I',d,i*16));flagdiff+=bool((x[0]^y[0])&0x8000);x[0]&=~0x8000;y[0]&=~0x8000
  for a1,b1 in zip(struct.unpack('<6e',struct.pack('<3I',*x[:3])),struct.unpack('<6e',struct.pack('<3I',*y[:3]))):
   if math.isfinite(a1) and math.isfinite(b1):diff.append(abs(a1-b1))
   else:nonfinite+=1
  a1=struct.unpack('<f',struct.pack('<I',x[3]))[0];b1=struct.unpack('<f',struct.pack('<I',y[3]))[0]
  if math.isfinite(a1) and math.isfinite(b1):depthdiff.append(abs(a1-b1))
 report['targets']['5']={'packed_halves_abs_difference':stats(diff),'view_depth_abs_difference':stats(depthdiff),'protection_flag_mismatches':flagdiff,'nonfinite_half_pairs':nonfinite}
print(json.dumps(report,indent=2,allow_nan=False))
