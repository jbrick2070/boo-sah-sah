"""Independent scalar source-formula checks for two authored rotor vertices."""
import math

def add(*v): return tuple(sum(a) for a in zip(*v))
def mul(v,s): return tuple(x*s for x in v)
def dot(a,b): return sum(x*y for x,y in zip(a,b))
def cross(a,b): return (a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0])
def length(v): return math.sqrt(dot(v,v))
def norm(v): return mul(v,1/max(length(v),1e-6))
def mix(a,b,t): return a*(1-t)+b*t
def smooth(a,b,v):
 t=min(1,max(0,(v-a)/(b-a)));return t*t*(3-2*t)
def source_vertex(vert,inst,hub=(0.,4.,10.)):
 detail=1;segments=24+8*detail;strands=1+detail;layer=6*strands*segments
 if inst>=2*layer:return [0.0]*12
 surface=inst>=layer;strip=(inst%layer)//segments;rotor=strip//strands;strand=strip%strands
 ends=((-1,0),(1,0),(-1,1),(-1,1),(1,0),(1,1));side,end=ends[vert%6];u=(inst%segments+end)/segments
 axis=(0.,-1.,0.);rhub=.64;clock=1.;spin=-1 if rotor&1 else 1
 phase=2.13*rotor+2*math.pi*strand/strands+.16*.25
 lift=max(-axis[1],.25);padtravel=max(0,(hub[1]-3.73)/lift);foot=(hub[0]+axis[0]*padtravel,hub[2]+axis[2]*padtravel)
 onpad=math.hypot(foot[0],foot[1]+2)<4.78;travel=padtravel if onpad else max(0,(hub[1]+1.04)/lift)
 if surface:
  contact=1-smooth(1.6,6,travel)
  if contact<=.0001:return [0.0]*12
  cycle=(clock*.30+strand/strands+.09*rotor)%1;angle=2*math.pi*u+phase
  widthaxis=(math.cos(angle),0.,math.sin(angle));radius=.25+cycle*(1.35+.70*rhub)
  center=add(hub,mul(axis,travel),mul(widthaxis,radius))
  edge=1-smooth(4.48,4.78,math.hypot(center[0],center[2]+2)) if onpad else 1
  opacity=edge*contact*math.sin(math.pi*cycle)*(.50+.24*math.cos(2*angle-phase));width=.023+.030*cycle
 else:
  sd=norm(cross(axis,(0,0,1)));across=cross(axis,sd);angle=phase+spin*(.92*clock+4.8*u)
  radial=add(mul(sd,math.cos(angle)),mul(across,math.sin(angle)));radius=rhub*(.98-.35*u);trail=min(2.65,travel)
  center=add(hub,mul(axis,.13+(trail-.13)*u),mul(radial,radius))
  tangent=add(mul(axis,trail-.13),mul(add(mul(sd,-math.sin(angle)),mul(across,math.cos(angle))),spin*4.8*radius),mul(radial,-.35*rhub))
  widthaxis=norm(cross(center,tangent));opacity=math.sin(math.pi*u)*(.50-.14*u);width=.014+.029*u
 rel=add(center,mul(widthaxis,side*width));z=rel[2]
 if z<.18 or z>=52:return [0.0]*12
 hue=.5+.5*math.cos(phase+3*u+.23*clock);color=[mix(a,b,hue) for a,b in zip((.1,.78,.76),(.64,.27,.82))]
 return [rel[0],rel[1],.5*z,z,side,u,length(rel),opacity,*color,2]
if __name__=='__main__':
 for pair in ((0,16),(2,16),(0,400),(2,400),(0,768),(0,0)):
  print(pair,', '.join(f'{x:.9f}' for x in source_vertex(*pair)))
 print('on pad')
 for pair in ((0,16),(2,16),(0,400),(2,400),(0,768),(0,0)):
  print(pair,', '.join(f'{x:.9f}' for x in source_vertex(*pair,hub=(0.,4.,2.))))
