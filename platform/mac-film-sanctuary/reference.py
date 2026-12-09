"""Independent scalar source-formula fixtures for the sanctuary sky and spotlights."""
import math, re, sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent.parent/'mac-film-dawn'))
import reference_clouds as cloud

src=Path('assets/shaders/m2_mesh.hlsl').read_text()
def table(name):
 m=re.search(r'static const uint '+name+r'\[720\]\s*=\s*\{(.*?)\};',src,re.S)
 assert m
 values=[int(x[:-1],16) for x in re.findall(r'0x[0-9a-fA-F]+u',m.group(1))]
 assert len(values)==720
 return values
R,M=table('kSkyRayleigh'),table('kSkyMie')
def unpack(v):
 scale=2**((v>>27)-24)
 return tuple(x*scale for x in (v&511,(v>>9)&511,(v>>18)&511))
def sub(a,b):return tuple(x-y for x,y in zip(a,b))
def add(*vectors):return tuple(sum(v) for v in zip(*vectors))
def mul(v,x):return tuple(q*x for q in v)
def sun():
 r=math.radians(-6.5);return cloud.norm((-.92*math.cos(r),math.sin(r),-.38*math.cos(r)))
def sky(direction):
 d=cloud.norm(direction);s=sun();bearing=lambda v: tuple(x/max(math.hypot(v[0],v[2]),1e-4) for x in (v[0],v[2]))
 ue=math.sqrt(math.asin(cloud.sat(d[1]))*2/math.pi)*7
 az=math.acos(max(-1,min(1,cloud.dot(bearing(d),bearing(s)))))/math.pi
 ua=az**(1/1.5)*8;i=min(int(ue),6);j=min(int(ua),7);fe=ue-i;fa=ua-j;a=i*9+j;b=a+9
 def interp(table):
  points=[unpack(table[k]) for k in (a,a+1,b,b+1)]
  return tuple(cloud.mix(cloud.mix(points[0][c],points[1][c],fa),cloud.mix(points[2][c],points[3][c],fa),fe) for c in range(3))
 ray,mie=interp(R),interp(M);cg=cloud.dot(d,s);g=.78
 phase=(3/(8*math.pi))*((1-g*g)*(1+cg*cg))/((2+g*g)*(1+g*g-2*g*cg)**1.5)
 c=[ray[i]+mie[i]*phase for i in range(3)]
 if d[1]<0:
  weight=1-cloud.smooth(-.1,0,d[1]);haze=add(mul((.0582,.08392,.1746),.5),(.052,.032,.016))
  c=[cloud.mix(c[i],haze[i],weight) for i in range(3)]
 urban=cloud.sat(1-max(d[1]+.04,0)*3.8)**3
 return tuple(c[i]+(.032,.024,.016)[i]*urban for i in range(3))
def spot(side,mood):
 light,bloom,accent=mood;origin=(side*2.9,8,4);pan=(light-.5)*5;gel=accent*10+bloom*2.5
 target=(side*.25+math.sin(pan+side*.65)*2.65,4.3+(bloom-.45)*2.1,5.55+side*.35)
 wheel=.5+.5*math.sin(gel+side*1.4);cool=(.10,.80,1) if side<0 else (.35,.19,.85);warm=(.96,.24,.38) if side<0 else (1,.53,.18)
 rad=tuple(cloud.mix(cool[i],warm[i],wheel)*(1.05+.80*(bloom-.5)) for i in range(3))
 return origin,cloud.norm(sub(target,origin)),rad
def haze(eye,direction,mood=(.5,.35,.5)):
 ray=cloud.norm(direction);out=[0.,0.,0.]
 for side in (-1,1):
  origin,axis,rad=spot(side,mood);base=sub(eye,origin);dv=cloud.dot(ray,axis)
  t=max(0,min(16,(dv*cloud.dot(base,axis)-cloud.dot(base,ray))/max(1-dv*dv,.02)))
  path=add(base,mul(ray,t));along=cloud.dot(path,axis);radius=.08+.17*max(along,0)
  radial=sub(path,mul(axis,along));core=2**(-2*cloud.dot(radial,radial)/(radius*radius))
  reach=cloud.smooth(0,.5,along)*(1-cloud.smooth(4.8,7,along))
  for i in range(3):out[i]+=rad[i]*core*reach*(.36+.48*mood[1])
 return tuple(out)
def night_cloud(direction,time):
 d=cloud.norm(direction);origin=(.2,4.3,5.0);s=sun();sky0=[.3,.4,.6]
 visible=cloud.smooth(.008,.095,d[1]);
 if visible<.002:return tuple(sky0)
 wind=(time*.70,time*.24);low=cloud.layer(origin,d,145);p=tuple((low[i]-wind[i])*.013 for i in range(2));broad=cloud.noise(p)
 q=cloud.turn(p);lobe=cloud.noise((q[0]*2.14+13.4,q[1]*2.14+8.2));curl=(lobe[1]+broad[0],broad[2]-lobe[0])
 tuft=cloud.noise((p[0]*9.5+1.12*curl[0]+25.2,p[1]*9.5+1.12*curl[1]+2.4));wb=(.946,.324);cw=(-wb[1],wb[0]);wp=(cloud.dot(p,wb)*14,cloud.dot(p,cw)*37)
 fil=cloud.noise((wp[0]+2.8*curl[0]+tuft[0],wp[1]+2.8*curl[1]+2.7*tuft[0]));coarse=cloud.dot((broad[0],lobe[0],tuft[0]),(.54,.31,.15))
 fringe=1-cloud.smooth(.035,.17,abs(coarse-.52));density=coarse+fringe*.125*(fil[0]-.5);cover=cloud.smooth(.465,.64,density)
 h=cloud.layer(origin,d,335);high=cloud.turn(tuple((h[i]-1.38*wind[i])*.004 for i in range(2)));env=cloud.noise(tuple(x*1.25 for x in high))[0]
 streak=cloud.noise((high[0]*1.9+1.4*env,high[1]*11+4.7*env))[0];wisp=cloud.smooth(.51,.82,.69*streak+.31*env)
 ambient=(.0582,.08392,.1746);sky0=[sky0[i]+.45*ambient[i]*visible*wisp*.55 for i in range(3)]
 # At the night knot cloud edge == base, so rim and source neutral neural tint do not change it.
 uplight=.20+.80*cloud.sat(cloud.dot((d[0],d[2]),(.52,.85)))
 color=[.85*ambient[i]+(.052,.019,.005)[i]*uplight*(1-.74*d[1])*(.35+.65*cover) for i in range(3)]
 return tuple(cloud.mix(sky0[i],color[i],visible*cover*.84) for i in range(3))

if __name__=='__main__':
 eye=(0,5,-3);spots=[spot(s,(.5,.35,.5)) for s in (-1,1)]
 rays=[(.1,.5,.8),(-.3,-.15,.93),(0,1,0),(-.85,.2,-.45)]
 rays += [sub(add(o,mul(a,3)),eye) for o,a,_ in spots]
 for d in rays:print('sky/haze',d,*(f'{v:.9f}' for v in sky(d)),*(f'{v:.9f}' for v in haze(eye,d)))
 for d,t in [((.1,.5,.8),150),((.4,.2,.8),175),((-.3,.3,.9),194),((0,-.5,1),175)]:
  print('cloud',d,t,*(f'{v:.9f}' for v in night_cloud(d,t)))
