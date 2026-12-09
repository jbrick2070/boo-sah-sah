#!/usr/bin/env python3
"""Compact RGB previews: Metal, D3D, absolute difference; common coverage only."""
import math,struct,sys,zlib
from pathlib import Path
p=Path(sys.argv[1]);o=Path(sys.argv[2]);pre=len(sys.argv)>3 and sys.argv[3]=='prepass';prefix='prepass-d3d-' if pre else 'd3d-';w,h=640,360
m0=(p/'metal-0.rgba16f').read_bytes();d0=(o/(prefix+'0.bin')).read_bytes()
mask=[struct.unpack_from('<e',m0,i*8+6)[0]>.5 and struct.unpack_from('<e',d0,i*8+6)[0]>.5 for i in range(w*h)]
def png(path,width,height,pixels):
 def chunk(t,data):return struct.pack('>I',len(data))+t+data+struct.pack('>I',zlib.crc32(t+data)&0xffffffff)
 raw=b''.join(b'\x00'+pixels[y*width*3:(y+1)*width*3] for y in range(height))
 path.write_bytes(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>2I5B',width,height,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(raw,6))+chunk(b'IEND',b''))
def tone(v):return round(255*((max(0,v)/(1+max(0,v)))**(1/2.2))) if math.isfinite(v) else 255
for slot in (0,2,3,4):
 m=(p/f'metal-{slot}.rgba16f').read_bytes();d=(o/(prefix+str(slot)+'.bin')).read_bytes();out=bytearray(w*3*h*3)
 for i in range(w*h):
  if not mask[i]:continue
  mv=struct.unpack_from('<4e',m,i*8);dv=struct.unpack_from('<4e',d,i*8);y,x=divmod(i,w)
  for k in range(3):
   va,vb=mv[k],dv[k]
   if slot==2:va=va*.5+.5;vb=vb*.5+.5
   out[(y*w*3+x)*3+k]=tone(va);out[(y*w*3+x+w)*3+k]=tone(vb)
   delta=abs(va-vb) if math.isfinite(va) and math.isfinite(vb) else math.inf
   out[(y*w*3+x+w*2)*3+k]=tone(delta*8)
 png(o/(prefix+str(slot)+'-common.png'),w*3,h,out)
