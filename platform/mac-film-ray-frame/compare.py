#!/usr/bin/env python3
"""Compare eight independent source render targets, D32, and a ray-mask control."""
import importlib.util,json,math,pathlib,struct,sys
base=pathlib.Path(__file__).resolve().parents[2];sp=importlib.util.spec_from_file_location('png',base/'tools/compare_captures.py')
png=importlib.util.module_from_spec(sp);sys.dont_write_bytecode=True;sp.loader.exec_module(png)
work=pathlib.Path(sys.argv[1]);raster=pathlib.Path(sys.argv[2]);ev=work/'evidence';ev.mkdir(exist_ok=True)
W,H=320,180; N=W*H
fmts=['4e','f','4e','4e','4e','4I','4e','f','f'];report={};failures=[]
def ck(x,why):
    if not x:failures.append(why)
def load(r,k,j):
    buf=(r/f'{k}-{j}.bin').read_bytes();fmt='<'+fmts[j]
    if len(buf)!=struct.calcsize(fmt)*N:raise ValueError(f'{k}/{j}: bad length')
    rows=list(struct.iter_unpack(fmt,buf))
    if not all(math.isfinite(n) for x in rows for n in x):raise ValueError(f'{k}/{j}: nonfinite values')
    return rows
def stats(vals):
    a=sorted(vals);return {'mean':sum(a)/len(a),'p99':a[int(.99*(len(a)-1))],'max':a[-1]}
def diff(a,b,which,channels):
    return stats(abs(a[i][c]-b[i][c]) for i in which for c in channels)
def packed(a):
    x,y,z,depth=a;protect=bool(x&0x8000);v=struct.unpack('<6e',struct.pack('<3I',x&~0x8000,y,z));d=struct.unpack('<f',struct.pack('<I',depth))[0]
    return v+(d,float(protect))
def tone(x):x=max(x,0);return round(255*(x/(1+x))**(1/2.2))
def mean_color_error(a,b,i):return sum(abs(a[i][c]-b[i][c]) for c in range(3))/3
images=[]
for case in ['orchid','cut29','cut36']:
    r=work/case;case_result={};report[case]=case_result
    coverage={};raw_distance={};cols={};depth={}
    for api in ('metal','d3d'):
        for ctrl in ('','masked-'):
            k=ctrl+api;z=load(r,k,8);d=load(r,k,1);c=load(r,k,0)
            ck(all(0<t[0]<=3200.001 for t in d),case+'/'+k+' holes or range')
            ck(all(0<=t[0]<=1 for t in z),case+'/'+k+' D32 range')
            coverage[k]={i for i,t in enumerate(d) if t[0]<3199}
            ck(coverage[k]=={i for i,t in enumerate(z) if t[0]<1.},case+'/'+k+' D32 mask/linear depth mismatch')
            depth[k]=z;raw_distance[k]=d;cols[k]=c
        ck(depth[api]==depth['masked-'+api] and raw_distance[api]==raw_distance['masked-'+api],case+'/'+api+' ray mask moved raster geometry')
    common=sorted(coverage['metal']&coverage['d3d']);bg=sorted(set(range(N))-(coverage['metal']|coverage['d3d']))
    ck(len(common)>100 and len(bg)>100,case+' missing surfaces/sky')
    case_result['coverage']={k:len(coverage[k]) for k in ('metal','d3d')};case_result['coverage_disagreement']=len(coverage['metal']^coverage['d3d'])
    # The ray pipeline must preserve the established same-device raster prepass exactly;
    # its documented cross-API alpha differences remain in the results.
    if case=='orchid':
        ck(case_result['coverage_disagreement']==0,case+' orchid mask changed')
        for api,old in [('metal','orchid-distance.r32f'),('d3d','d3d-distance.r32f')]:
            prior={i for i,(z,) in enumerate(struct.iter_unpack('<f',(raster/old).read_bytes())) if z>0}
            ck(prior==coverage[api],case+'/'+api+' prior raster coverage changed')
    else:
        case_result['same_device_raster_D32_byte_exact']={}
        for api,old in [('metal','metal-depth.d32f'),('d3d','d3d-depth.d32f')]:
            exact=(r/f'{api}-8.bin').read_bytes()==(raster/case/old).read_bytes()
            case_result['same_device_raster_D32_byte_exact'][api]=exact
            ck(exact,case+'/'+api+' previous alpha prepass depth changed')

    case_result['mask_effect']={}
    for api in ('metal','d3d'):
        c,mc=cols[api],cols['masked-'+api];effect=sum(mean_color_error(c,mc,i)>.001 for i in coverage[api]);sky_effect=sum(mean_color_error(c,mc,i)>.001 for i in bg)
        case_result['mask_effect'][api]={'geometry_pixels_over_0.001':effect,'sky_pixels_over_0.001':sky_effect}
        ck(effect>10,case+'/'+api+' no meaningful ray effect')
    for ctrl in ('','masked-'):
        a,b=ctrl+'metal',ctrl+'d3d';name='native' if not ctrl else 'ray_mask_zero'
        m={'hdr_rgb':diff(cols[a],cols[b],common,range(3)),'sky_hdr_rgb':diff(cols[a],cols[b],bg,range(3)),
           'scene_distance':diff(raw_distance[a],raw_distance[b],common,[0]),'hardware_depth':diff(depth[a],depth[b],common,[0])}
        for j,label in [(2,'normal_roughness'),(3,'diffuse_radiance'),(4,'specular_radiance'),(5,'packed_modulation'),(6,'world_motion'),(7,'focus_distance')]:
            ma,wb=load(r,a,j),load(r,b,j)
            sky_expected={2:(0,1,0,1),3:(0,0,0,0),4:(0,0,0,0),5:(0,0,0,struct.unpack('<I',struct.pack('<f',600000.))[0]),6:(0,0,0,0),7:(3200,)}[j]
            ck(all(ma[i]==sky_expected and wb[i]==sky_expected for i in bg),case+'/'+name+f' invalid original sky target {j}')
            if j==5:
                ma,wb=[packed(v) for v in ma],[packed(v) for v in wb];ck(all(math.isfinite(v) for rr in (ma,wb) for x in rr for v in x),case+'/packed nonfinite')
                m[label]=diff(ma,wb,common,range(6));m['view_z']=diff(ma,wb,common,[6]);m['protect_bit_disagreement']=sum(ma[i][7]!=wb[i][7] for i in common)
            elif j in (3,4):
                m[label]=diff(ma,wb,common,range(3));m[label+'_hit_distance']=diff(ma,wb,common,[3])
            else:m[label]=diff(ma,wb,common,range(len(ma[0])))
            m[label+'_nonzero_pixels']={api:sum(any(v!=0 for v in rows[i]) for i in common) for api,rows in [('metal',ma),('d3d',wb)]}
        ck(m['normal_roughness']['mean']<.02 and m['normal_roughness']['p99']<.08,case+'/'+name+' normal/roughness guide drift')
        ck(m['diffuse_radiance']['p99']<.04 and m['specular_radiance']['p99']<.06,case+'/'+name+' split radiance drift')
        ck(m['diffuse_radiance_hit_distance']['p99']<.05 and m['specular_radiance_hit_distance']['p99']<.05,case+'/'+name+' secondary-hit distance drift')
        ck(m['packed_modulation']['mean']<.01 and m['packed_modulation']['p99']<.06 and m['view_z']['p99']<.005 and m['protect_bit_disagreement']==0,case+'/'+name+' modulation or view depth drift')
        ck(m['world_motion']['max']==0 and all(x==0 for x in m['world_motion_nonzero_pixels'].values()),case+'/'+name+' unexpected motion on static packets')
        ck(m['focus_distance']['p99']<.005,case+'/'+name+' focus-depth drift')
        case_result[name]=m
        ck(m['scene_distance']['p99']<.005 and m['hardware_depth']['p99']<.001,case+'/'+name+' primary depth mismatch')
        ck(m['hdr_rgb']['mean']<.007 and m['hdr_rgb']['p99']<.055,case+'/'+name+' HDR outside diagnostic tolerance')
        ck(m['sky_hdr_rgb']['mean']<.005,case+'/'+name+' sky HDR outside diagnostic tolerance')
    images.append([cols['masked-metal'],cols['metal'],cols['d3d']])
    print(case,json.dumps(dict(coverage=case_result['coverage'],mask=case_result['coverage_disagreement'],hdr=case_result['native']['hdr_rgb'],ray_effect=case_result['mask_effect'])))
report['diagnostic_failures']=failures
(ev/'comparison.json').write_text(json.dumps(report,indent=2)+'\n')
# 1:2 sample preview. Measurements use full resolution. Columns share the same fixed tonemap.
rows=[]
for panels in images:
    for y in range(0,H,2):rows.append(b''.join(bytes(tone(v) for v in p[y*W+x][:3]) for p in panels for x in range(0,W,2)))
png.write_png(ev/'ray-frame-comparison.png',3*(W//2),len(rows),rows)
if failures:raise ValueError('; '.join(failures))
