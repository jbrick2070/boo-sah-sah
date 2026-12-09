#!/usr/bin/env python3
import pathlib,shutil,struct,sys
w=pathlib.Path(sys.argv[1]);out=w/'inputs';out.mkdir();rows=[]
def fixture(name,route='A',n=0,timeline=1,frame=5040000,view=1,scene=1,mode=3,width=64,height=36,source=0,scale=1,clamp=0):
 # Both APIs consume the same source shader inputs. Windows receives the explicit
 # expected accumulation index; Metal derives it from history identity.
 rows.append(f'{name} {route} {width} {height} {timeline} {frame} {view} {scene} {mode} {n} {scale} {clamp}')
 dest=out/name;dest.mkdir()
 if route=='F' or name.startswith('film'):
  for i,f in enumerate(('hdr','normal','diffuse','specular','mod')):
   shutil.copyfile(w/f'film{source}'/f'metal-{[0,2,3,4,5][i]}.bin',dest/f)
  return
 data=[bytearray() for _ in range(5)]
 for y in range(height):
  for x in range(width):
   if route=='A':
    v=10 if (x+3*source)%31<4 else (1+(x+source)%7)/8
    rgb=[v,(1+source)/4,(x+y)%4*.5]
    if (x,y)==(4,3):rgb=[512,128,32]
    data[0]+=struct.pack('<4e',*rgb,(1+source)/8)
    continue
   right=x>=width//2;spot=x==18 and y==18
   data[0]+=struct.pack('<4e',.25,.125,.375,.75)
   nz=-1 if name=='normal' and right else 1
   data[1]+=struct.pack('<4e',0,0,nz,.025 if name=='mirror' else .6)
   data[2]+=struct.pack('<4e',64 if spot else (3 if right else .125),.5,.125,1.25)
   data[3]+=struct.pack('<4e',.25,48 if spot else (4 if right else .125),.375,.8)
   z=800 if name=='far' else 32 if name=='depth' and right else 4
   mod=bytearray(struct.pack('<6ef',1,1,1,1,1,1,z))
   if name=='protected' and spot:mod[1]|=128
   data[4]+=mod
 for i,f in enumerate(('hdr','normal','diffuse','specular','mod')):
  if data[i]:(dest/f).write_bytes(data[i])
for i in range(4):fixture(f'hold{i}',n=i,source=i)
fixture('seek',timeline=2,source=3);fixture('advance',timeline=2,frame=5040800,source=2)
fixture('view',timeline=2,frame=5040800,view=2,source=1)
fixture('geometry',timeline=2,frame=5040800,view=2,scene=2,source=2)
fixture('mode',timeline=2,frame=5040800,view=2,scene=2,mode=1,source=0)
fixture('resize',timeline=2,frame=5040800,view=2,scene=2,mode=1,width=32,height=24,source=3)
for name in ['flat','depth','normal','mirror','center','protected','far','bypass']:
 fixture(name,'S',scale=0 if name=='bypass' else 1,clamp=int(name in ('center','protected')))
for i in range(3):fixture('filmsp'+str(i),'S',source=i,width=320,height=180,scale=1/(1+.35*i))
for i in range(3):fixture('film'+str(i),'F',n=i,source=i,width=320,height=180,scale=1/(1+.35*i))
(out/'cases.txt').write_text('\n'.join(rows)+'\n')
