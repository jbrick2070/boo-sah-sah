"""Independent double-precision source-formula samples for the Shenzhen sky."""
import math, sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent.parent/'mac-film-sanctuary'))
import reference as common
cloud=common.cloud
R,M=common.R,common.M

def sun():
 r=math.radians(-6.5)
 return cloud.norm((-.48*math.cos(r),.865*math.sin(r),.72*math.cos(r)))
def knot(): return max(0,min(1,(math.degrees(math.asin(sun()[1]))+6.5)/2))
def ambient(): return tuple(cloud.mix(a,b,knot()) for a,b in zip((.0582,.08392,.1746),(.08222,.1077,.2147)))
def sky(direction):
 d=cloud.norm(direction);s=sun();bearing=lambda v: tuple(x/max(math.hypot(v[0],v[2]),1e-4) for x in (v[0],v[2]))
 ue=math.sqrt(math.asin(cloud.sat(d[1]))*2/math.pi)*7
 az=math.acos(max(-1,min(1,cloud.dot(bearing(d),bearing(s)))))/math.pi
 ua=az**(1/1.5)*8;i=min(int(ue),6);j=min(int(ua),7);fe=ue-i;fa=ua-j;a=i*9+j;b=a+9
 def interp(table,offset):
  points=[common.unpack(table[k+offset]) for k in (a,a+1,b,b+1)]
  return tuple(cloud.mix(cloud.mix(points[0][c],points[1][c],fa),cloud.mix(points[2][c],points[3][c],fa),fe) for c in range(3))
 ray=tuple(cloud.mix(x,y,knot()) for x,y in zip(interp(R,0),interp(R,72)))
 mie=tuple(cloud.mix(x,y,knot()) for x,y in zip(interp(M,0),interp(M,72)))
 cg=cloud.dot(d,s);g=.78
 phase=(3/(8*math.pi))*((1-g*g)*(1+cg*cg))/((2+g*g)*(1+g*g-2*g*cg)**1.5)
 c=[ray[i]+mie[i]*phase for i in range(3)]
 if d[1]<0:
  weight=1-cloud.smooth(-.1,0,d[1]);haze=common.add(common.mul(ambient(),.5),(.052,.032,.016))
  c=[cloud.mix(c[i],haze[i],weight) for i in range(3)]
 urban=cloud.sat(1-max(d[1]+.04,0)*3.8)**3
 warm=cloud.smooth(.52,.99,cloud.dot((d[0],d[2]),(-.62,.78)))
 cool=cloud.smooth(.57,.99,cloud.dot((d[0],d[2]),(.64,.77)))
 low=2**(-95*(d[1]-.018)**2)
 return tuple(c[i]+(.032,.024,.016)[i]*urban+low*(warm*(.136,.056,.024)[i]+cool*(.012,.068,.084)[i]) for i in range(3))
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
 amb=ambient();sky0=[sky0[i]+.45*amb[i]*visible*wisp*.55 for i in range(3)]
 # At the night knot cloud edge == base, so rim and source neutral neural tint do not change it.
 uplight=.20+.80*cloud.sat(cloud.dot((d[0],d[2]),(-.62,.78)))
 color=[.85*amb[i]+(.052,.019,.005)[i]*uplight*(1-.74*d[1])*(.35+.65*cover) for i in range(3)]
 return tuple(cloud.mix(sky0[i],color[i],visible*cover*.84) for i in range(3))

if __name__=='__main__':
 for d in ((.1,.5,.8),(-.3,-.15,.93),(0,1,0),(-.55,.02,.83),(.64,.02,.77),(-.9,.06,-.4)):
  print('sky',d,*(f'{v:.9f}' for v in sky(d)))
 for d,t in (((.1,.5,.8),245),((.4,.2,.8),255),((-.3,.3,.9),274),((0,-.5,1),260)):
  print('cloud',d,t,*(f'{v:.9f}' for v in night_cloud(d,t)))
