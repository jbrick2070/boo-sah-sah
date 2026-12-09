#!/usr/bin/env python3
import json,math,pathlib,statistics,struct,sys
p=pathlib.Path(sys.argv[1]); results={}
for name in ['down-first','down-later','up','up-add','composite-film','composite-nodof','composite-aov']:
 a=(p/('metal-'+name+'.rgba16f')).read_bytes();b=(p/('d3d-'+name+'.rgba16f')).read_bytes()
 if len(a)!=len(b) or len(a) not in (32*18*8,64*36*8):raise SystemExit(name+': invalid dimensions')
 m=struct.unpack('<'+'e'*(len(a)//2),a);d=struct.unpack('<'+'e'*(len(b)//2),b)
 if not all(math.isfinite(v) for v in (*m,*d)):raise SystemExit(name+': nonfinite output')
 if any(v!=1 for v in m[3::4]) or any(v!=1 for v in d[3::4]):raise SystemExit(name+': unexpected alpha')
 errors=sorted(abs(x-y) for i,(x,y) in enumerate(zip(m,d)) if i%4!=3)
 mean=statistics.fmean(errors);p99=errors[int((len(errors)-1)*.99)];maximum=errors[-1]
 changed=sum(x!=y for i,(x,y) in enumerate(zip(m,d)) if i%4!=3)
 results[name]={'width':32 if name.startswith('down') else 64,'height':18 if name.startswith('down') else 36,'mean':mean,'p99':p99,'max':maximum,'unequal_components':changed,'metal_range':[min(m),max(m)]}
 print(f'{name}: mean {mean:.8g}, p99 {p99:.8g}, max {maximum:.8g}, unequal RGB components {changed}')
 if max(m)-min(m)<0.01:raise SystemExit(name+': output lacks variation')
 limit=(0.00015,0.002,0.01) if name=='up-add' else (0.0001,0.001,0.04)
 if mean>limit[0] or p99>limit[1] or maximum>limit[2]:raise SystemExit(name+': cross-device error exceeds fixture limits')
def changed(a,b,device):
 x=struct.unpack('<'+'e'*(len((p/(device+'-'+a+'.rgba16f')).read_bytes())//2),(p/(device+'-'+a+'.rgba16f')).read_bytes())
 y=struct.unpack('<'+'e'*(len((p/(device+'-'+b+'.rgba16f')).read_bytes())//2),(p/(device+'-'+b+'.rgba16f')).read_bytes())
 return sum(any(x[i+j]!=y[i+j] for j in range(3)) for i in range(0,len(x),4))
controls={}
for device in ('metal','d3d'):
 controls[device]={'first_vs_later_downsample':changed('down-first','down-later',device),'additive_vs_replace':changed('up','up-add',device),'film_vs_no_dof':changed('composite-film','composite-nodof',device),'film_vs_aov':changed('composite-film','composite-aov',device)}
 if min(controls[device].values())==0:raise SystemExit('A fixture control did not exercise its branch on '+device)
print('branch controls:',controls);results['branch_controls']=controls
(p/'comparison.json').write_text(json.dumps(results,indent=2)+'\n')
