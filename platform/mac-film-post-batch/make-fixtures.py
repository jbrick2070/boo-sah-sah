#!/usr/bin/env python3
"""Deterministic source-format HDR, distance and post constants for GPU replay."""
import math,pathlib,struct,sys
p=pathlib.Path(sys.argv[1]);p.mkdir(parents=True,exist_ok=True)
w,h=64,36
hdr=bytearray();depth=bytearray()
for y in range(h):
 for x in range(w):
  r=x/(w-1);g=y/(h-1);b=((x*37+y*19)%101)/100
  hot=12 if (x-33)**2+(y-17)**2<9 else 1
  hdr+=struct.pack('<eeee',r*hot*3,g*hot*1.5,b*hot*2,1)
  d=1.5+8*r if x<32 else 30+60*g
  depth+=struct.pack('<f',d)
(p/'hdr.rgba16f').write_bytes(hdr);(p/'depth.r32f').write_bytes(depth)
def constants(name,flags,seed=911,exposure=.94,intensity=.23,focus=5,focusweight=.5,anamorphic=.6):
 grade=[1.04,.98,.92,1.08,.005,.002,.001,.95,1.02,1.08,.92,.96,1.03,1.05,1.01,.95]
 vals=struct.pack('<ffffIIffffff',1/w,1/h,.8,(.24 if name.startswith("composite") else 1),flags,seed,exposure,intensity,focus,focusweight,anamorphic,0)+struct.pack('<16f',*grade)
 assert len(vals)==112;(p/(name+'.constants')).write_bytes(vals)
constants('down-first',1,intensity=.7203)
constants('down-later',0,intensity=1)
constants('up',0,intensity=1.44)
constants('up-add',0,intensity=1.44)
constants('composite-film',(6<<12)|(3<<8))
constants('composite-nodof',(6<<12))
constants('composite-aov',(6<<12)|1)
