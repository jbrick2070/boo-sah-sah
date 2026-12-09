#!/usr/bin/env python3
"""Measure the HDR difference caused by path sampling independently on each device."""
import importlib.util,json,math,pathlib,struct,sys
sys.dont_write_bytecode=True
w,out=map(pathlib.Path,sys.argv[1:]); ns=(w/'cases.txt').read_text().splitlines();n=320*180
def load(name,api):
 def rd(s):return (w/name/(api+'-'+s+'.bin')).read_bytes()
 im=list(struct.iter_unpack('<4e',rd('0')));depth=rd('8');dist=rd('1');hits,queries,marker=struct.unpack('<3I',rd('counter'))
 assert len(im)==n and len(depth)==len(dist)==n*4 and queries>0
 assert all(math.isfinite(x) for px in im for x in px)
 return im,depth,dist,queries,marker
def mask(z):return [v[0]<1 for v in struct.iter_unpack('<f',z)]
def stats(vals):
 v=sorted(vals);return {'n':len(v),'mean':sum(v)/len(v),'p99':v[math.floor(.99*(len(v)-1))],'max':v[-1]}
result={'size':[320,180],'cases':{},'deltas':{}}
ref={}
for api in ('metal','d3d'):
 refs={}
 for name in ns:
  a,z,t,q,m=load(name,api);prior='cutoff' if name.startswith('cut') else 'offmiss' if name.endswith('miss') else 'off'
  if name==prior:refs[prior]=(a,z,t)
  b,bz,bt=refs[prior];assert z==bz and t==bt, (api,name,'path changed primary depth')
  expectHigh = name in ('high','temporal0','temporal1','replay','highmiss')
  assert bool(m&1)==expectHigh,(api,name,m)
  delta=[max(abs(p[i]-j[i]) for i in range(3)) for p,j in zip(a,b)]
  assert not any(v and not f for v,f in zip(delta,mask(z))), (api,name,'path affected sky')
  changed=sum(x>.0001 for x in delta);e=result['cases'].setdefault(name,{})
  e[api]={'ray_queries':q,'high_path_marker':m&1,'changed_from_off':changed,'max_delta':max(delta)}
  if name not in (prior,'cuthigh'): assert changed>8,(name,api,changed)
  if name=='cuthigh':assert max(delta)==0 and q==result['cases']['cutoff'][api]['ray_queries']
  if name=='replay':assert a==ref[(api,'temporal0')]
  if name in ('off','low','medium','high','temporal0','temporal1','offmiss','highmiss'):ref[(api,name)]=a
 for x,y in [('low','medium'),('medium','high'),('temporal0','temporal1')]:
  count=sum(max(abs(v[i]-s[i]) for i in range(3))>.0001 for v,s in zip(ref[(api,x)],ref[(api,y)]))
  assert count>8,(api,x,y,count)
  result['deltas'].setdefault(x+' vs '+y,{})[api]=count
 for x,y in [('low','medium'),('medium','high')]:assert result['cases'][y][api]['ray_queries']>result['cases'][x][api]['ray_queries']
 for x,y in [('off','high'),('offmiss','highmiss')]:
  if x=='off':continue
  count=0
  for a,b,c,d in zip(ref[(api,'high')],ref[(api,'off')],ref[(api,y)],ref[(api,x)]):
   count+=max(abs((a[i]-b[i])-(c[i]-d[i])) for i in range(3))>.001
  assert count>0,(api,'path did not respond to mesh visibility')
  result['deltas'].setdefault('path lighting changed by secondary geometry',{})[api]=count
for name in ns:
 a,z,_,_,_=load(name,'metal');b,k,_,_,_=load(name,'d3d');mz,mk=mask(z),mask(k)
 common=[i for i,(f,g) in enumerate(zip(mz,mk)) if f and g];err=stats([abs(a[i][j]-b[i][j]) for i in common for j in range(3)])
 result['cases'][name]['foreground_hdr_absolute_error']=err
 result['cases'][name]['coverage_disagreement']=sum(f!=g for f,g in zip(mz,mk))
 assert result['cases'][name]['coverage_disagreement'] <= (32 if name.startswith('cut') else 0),(name,'coverage disagreement')
 assert err['mean']<.005 and err['p99']<.03,(name,err)
 if name in ('low','medium','high','temporal0','temporal1','highmiss'):
  off='offmiss' if name=='highmiss' else 'off'
  am,bm=ref[('metal',off)],ref[('d3d',off)]
  change=[i for i in common if max(abs(a[i][j]-am[i][j]) for j in range(3))>.0001 or max(abs(b[i][j]-bm[i][j]) for j in range(3))>.0001]
  de=stats([abs((a[i][j]-am[i][j])-(b[i][j]-bm[i][j])) for i in change for j in range(3)])
  result['cases'][name]['path_delta_error_on_changed_pixels']=de
  assert de['mean']<.00075 and de['p99']<.005 and de['max']<.02,(name,de)
out.mkdir(parents=True,exist_ok=True);(out/'cross-gpu.json').write_text(json.dumps(result,indent=2)+'\n')
print('PASS original path budgets, High marker, masked secondary geometry, source cutout exclusion, seed replay and foreground RGB comparisons')

# Crop once from objective high-vs-off differences and apply one exposure to both APIs.
spec=importlib.util.spec_from_file_location('capture_png',pathlib.Path(__file__).resolve().parents[2]/'tools/compare_captures.py')
png=importlib.util.module_from_spec(spec);spec.loader.exec_module(png)
m0,mh,d0,dh=[ref[k] for k in [('metal','off'),('metal','high'),('d3d','off'),('d3d','high')]]
affected=[i for i in range(n) if any(abs(mh[i][c]-m0[i][c])>.0001 for c in range(3))]
xs=[i%320 for i in affected];ys=[i//320 for i in affected]
x0=max(0,min(xs)-4);x1=min(320,max(xs)+5);y0=max(0,min(ys)-4);y1=min(180,max(ys)+5)
def tone(x):return int(255*(max(0,x)/(1+max(0,x)))**(1/2.2)+.5)
rows=[]
for y in range(y0,y1):
 row=bytearray()
 for kind in range(4):
  for x in range(x0,x1):
   i=y*320+x
   px=mh[i] if kind==1 else m0[i] if kind==0 else [8*abs(b-a) for b,a in zip(mh[i] if kind==2 else dh[i],m0[i] if kind==2 else d0[i])]
   row.extend(bytes(tone(v) for v in px[:3])*3)
 rows.extend([bytes(row)]*3)
png.write_png(out/'orchid-path.png',4*(x1-x0)*3,(y1-y0)*3,rows)
