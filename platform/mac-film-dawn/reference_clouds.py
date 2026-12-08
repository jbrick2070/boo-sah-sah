"""Independent scalar evaluation of the authored full-detail cloud formula.

The neutral neural input is 0.5. Numbers are computed in Python double precision
and checked against the Metal GPU implementation by verify.mm.
"""
import math


def mix(a, b, t): return a * (1.0 - t) + b * t
def sat(x): return min(1.0, max(0.0, x))
def smooth(a, b, x):
    t = sat((x-a)/(b-a))
    return t*t*(3.0-2.0*t)
def turn(p): return (.8*p[0]-.6*p[1], .6*p[0]+.8*p[1])
def dot(a,b): return sum(x*y for x,y in zip(a,b))
def norm(v):
    d=math.sqrt(dot(v,v))
    return tuple(x/d for x in v)
def noise(p):
    cell=tuple(math.floor(x) for x in p)
    f=tuple(p[i]-cell[i] for i in range(2))
    w=tuple(x*x*(3-2*x) for x in f)
    seed=(cell[0]*0x8da6b343+cell[1]*0xd8163841)&0xffffffff
    n=[]
    for add in (0,0x8da6b343,0xd8163841,0x65bceb84):
        h=(seed+add)&0xffffffff
        h^=h>>16
        h=(h*0x7feb352d)&0xffffffff
        h^=h>>15
        n.append((h>>8)/16777216.0)
    rows=(mix(n[0],n[1],w[0]),mix(n[2],n[3],w[0]))
    slope=(6*f[0]*(1-f[0])*mix(n[1]-n[0],n[3]-n[2],w[1]),6*f[1]*(1-f[1])*(rows[1]-rows[0]))
    return (mix(rows[0],rows[1],w[1]),*slope)
def layer(origin,d,height):
    h=max(height-origin[1],1.0)
    travel=2*h/(math.sqrt(d[1]*d[1]+h/4800.0)+d[1])
    return (origin[0]+travel*d[0],origin[2]+travel*d[2])
def cloud(direction,time,panorama=0.0):
    d=norm(direction); origin=(.2,4.3,5.0); sun=norm((.8,.34,-.49)); sky=[.3,.4,.6]
    day=smooth(336,346,time); visible=smooth(.008,.095,d[1])*(1-panorama)
    if visible<.002: return tuple(sky)
    wind=(time*.70,time*.24); low=layer(origin,d,145)
    p=tuple((low[i]-wind[i])*.013 for i in range(2)); broad=noise(p)
    q=turn(p);lobe=noise((q[0]*2.14+13.4,q[1]*2.14+8.2))
    curl=(lobe[1]+broad[0],broad[2]-lobe[0])
    tuft=noise((p[0]*9.5+1.12*curl[0]+25.2,p[1]*9.5+1.12*curl[1]+2.4))
    wb=(.946,.324);cw=(-wb[1],wb[0]);wp=(dot(p,wb)*14,dot(p,cw)*37)
    fil=noise((wp[0]+2.8*curl[0]+tuft[0],wp[1]+2.8*curl[1]+2.7*tuft[0]))
    coarse=dot((broad[0],lobe[0],tuft[0]),(.54,.31,.15));fringe=1-smooth(.035,.17,abs(coarse-.52))
    density=coarse+fringe*.125*(fil[0]-.5);cover=smooth(.465,.64,density)
    h=layer(origin,d,335);high=turn(tuple((h[i]-1.38*wind[i])*.004 for i in range(2)))
    env=noise(tuple(x*1.25 for x in high))[0];streak=noise((high[0]*1.9+1.4*env,high[1]*11+4.7*env))[0]
    wisp=smooth(.51,.82,.69*streak+.31*env)
    wispLight=tuple(mix(a,b,day) for a,b in zip((.030,.043,.065),(.31,.31,.33)))
    base=tuple(mix(a,b,day) for a,b in zip((.024,.034,.051),(.32,.38,.48)))
    edge=tuple(mix(a,b,day) for a,b in zip((.119,.132,.153),(1.01,.86,.69)))
    sky=[sky[i]+wispLight[i]*visible*wisp*.55 for i in range(3)]
    light=norm((sun[0]+.0001,sun[2]));slope=.54*dot(broad[1:],light)+.66*dot(lobe[1:],turn(light))
    small=dot(tuft[1:],light)+fringe*.42*fil[2]*dot(cw,light)
    rim=sat(.45-slope*.78-small*.27-(density-.55)*1.1)
    uplight=(.20+.80*sat(dot((d[0],d[2]),(.52,.85))))*(1-day)
    color=[mix(base[i],edge[i],rim)+(.052,.019,.005)[i]*uplight*(1-.74*d[1])*(.35+.65*cover) for i in range(3)]
    return tuple(mix(sky[i],color[i],visible*cover*.84) for i in range(3))

if __name__=='__main__':
    for direction,time in [((.1,.5,.8),338.5),((.4,.2,.8),342),((-.3,.3,.9),350),((0,-.5,1),350),((.4,.2,.8),350)]:
        print(direction,time,*(f'{v:.9f}' for v in cloud(direction,time)))
