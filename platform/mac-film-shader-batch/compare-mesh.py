#!/usr/bin/env python3
"""Compare linear HDR and depth in identical M6 and D3D12 orchid packets."""
import json, math, pathlib, statistics, struct, sys
p=pathlib.Path(sys.argv[1])
def require(test,why):
    if not test: raise ValueError(why)
def values(name,fmt,n):
    raw=(p/name).read_bytes();require(len(raw)==n*struct.calcsize(fmt),f'{name} length differs')
    v=[x[0] for x in struct.iter_unpack('<'+fmt,raw)];require(all(map(math.isfinite,v)),f'{name} contains nonfinite values')
    return v
def stats(d):
    d.sort();return {'mean':statistics.mean(d),'p99':d[int(len(d)*.99)],'max':d[-1]}
cut='--cutout' in sys.argv[2:];facade='--facade' in sys.argv[2:]
n=320*180
md=values('orchid-distance.r32f','f',n);wd=values('d3d-distance.r32f','f',n)
require(wd==values('d3d-dof.r32f','f',n),'D3D12 depth and depth-of-field differ')
mc=values('orchid-beauty.rgb32f','f',n*3);wc=values('d3d.rgba16f','e',n*4)
mask=[i for i in range(n) if md[i]>0 and wd[i]>0]; mismatch=sum((a>0)!=(b>0) for a,b in zip(md,wd))
require(len(mask)>500,'Trivial coverage');require(all(x==-1 or x>0 for x in md+wd),'Unexpected distance clear value')
color=stats([abs(mc[3*i+k]-wc[4*i+k]) for i in mask for k in range(3)])
dist=stats([abs(md[i]-wd[i]) for i in mask])
result={'metal_pixels':sum(x>0 for x in md),'d3d_pixels':sum(x>0 for x in wd),'common_pixels':len(mask),'coverage_disagreement':mismatch,'linear_hdr_rgb':color,'distance':dist}
if cut:
    metalZ=values('metal-depth.d32f','f',n);d3dZ=values('d3d-depth.d32f','f',n)
    for depth,distance in [(metalZ,md),(d3dZ,wd)]:
        require(all(0<=z<=1 and ((z<1)==(d>0)) for z,d in zip(depth,distance)),'Hardware depth and shaded cutout mask differ')
    result['covered_hardware_depth']=stats([abs(metalZ[i]-d3dZ[i]) for i in mask])
    result['coverage_iou']=len(mask)/(len(mask)+mismatch)
    # Hardware anisotropic footprints need not agree on every thresholded leaf edge.
    # Keep full-image errors above and separately compare color on matching depth surfaces.
    same=[i for i in mask if abs(md[i]-wd[i])<.002]
    require(same,'No matching cutout surfaces')
    result['same_surface_fraction']=len(same)/len(mask)
    result['same_surface_rgb']=stats([abs(mc[3*i+k]-wc[4*i+k]) for i in same for k in range(3)])
if facade:
    metalZ=values('metal-depth.d32f','f',n);d3dZ=values('d3d-depth.d32f','f',n)
    for depth,distance in [(metalZ,md),(d3dZ,wd)]:
        require(all(0<=z<=1 and ((z<1)==(d>0)) for z,d in zip(depth,distance)),'Facade depth and shaded mask differ')
    result['covered_hardware_depth']=stats([abs(metalZ[i]-d3dZ[i]) for i in mask])
    for slot in range(2,7):
        fmt='I' if slot==5 else 'e'
        ma=values(f'metal-target{slot}.bin',fmt,n*4);wa=values(f'd3d-target{slot}.bin',fmt,n*4)
        errors=[abs(ma[i*4+k]-wa[i*4+k]) for i in mask for k in range(4)]
        result[f'target{slot}_max_difference']=max(errors)
        if slot==2:
            # A subpixel shared edge can resolve to either adjacent original primitive.
            # Classify using the authored constant roughness, verify each differing texel
            # is a material or silhouette boundary on both backends, and keep the global max.
            def material(v,i): return round(v[i*4+3],2)
            same=[i for i in mask if material(ma,i)==material(wa,i)]
            seams=[i for i in mask if material(ma,i)!=material(wa,i)]
            for v,depth in [(ma,md),(wa,wd)]:
                require({material(v,i) for i in mask}=={.14,.34},'Missing facade display or bezel')
                for i in seams:
                    x,y=i%320,i//320
                    neighbors=[yy*320+xx for yy in range(max(0,y-1),min(180,y+2)) for xx in range(max(0,x-1),min(320,x+2))]
                    labels={material(v,j) if depth[j]>0 else 'background' for j in neighbors}
                    require(len(labels)>1,'Material disagreement inside an uninterrupted facade surface')
            matching_max=max(abs(ma[i*4+k]-wa[i*4+k]) for i in same for k in range(4))
            result['display_bezel_disagreements']=len(seams)
            result['normal_roughness_max_same_material']=matching_max
            require(len(seams)<=8 and matching_max<.003,'Facade material area or within-material normals differ')
        elif slot==5:
            sentinel=struct.unpack('<I',struct.pack('<f',600000))[0]
            require(all(ma[i*4:i*4+4]==[0,0,0,sentinel] and wa[i*4:i*4+4]==[0,0,0,sentinel] for i in mask),'Wrong emissive packed sentinel')
        else:
            require(all(ma[i*4+k]==0 and wa[i*4+k]==0 for i in mask for k in range(4)),'Unexpected radiance or motion')
(p/'mesh-comparison.json').write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(result,indent=2))
# Limited to this fixed packet and the tested 320x180 camera.
if cut:
    require(result['coverage_iou']>=.97,'Cutout masks differ by more than 3 percent of their union')
    require(result['same_surface_fraction']>=.95,'Cutout selected different surfaces on more than 5 percent of common pixels')
    require(result['same_surface_rgb']['mean']<.01 and result['same_surface_rgb']['p99']<.05,'Cutout same-surface colors differ')
else:
    require(mismatch<=8 and dist['p99']<.001 and dist['max']<.02,'Geometry mismatch')
    require(color['mean']<.003 and color['p99']<.02 and color['max']<.15,'Covered mesh RGB mismatch')
# A diagnostic tonemap for easy inspection. Metrics above use the unmapped linear values.
import importlib.util
spec=importlib.util.spec_from_file_location('compare_captures',pathlib.Path(__file__).resolve().parents[2]/'tools/compare_captures.py')
writer=importlib.util.module_from_spec(spec);sys.dont_write_bytecode=True;spec.loader.exec_module(writer)
def mapped(v):
    v=max(0,v);return round(255*(v/(1+v))**(1/2.2))
def pixel(x,y):
    i=y*320+x%320
    if x < 320: return bytes(mapped(mc[i*3+c]) for c in range(3)) if md[i]>0 else b'\x17\x17\x17'
    return bytes(mapped(wc[i*4+c]) for c in range(3)) if wd[i]>0 else b'\x17\x17\x17'
writer.write_png(p/('cutout-m6-left-d3d-right.png' if cut else 'facade-m6-left-d3d-right.png' if facade else 'orchid-m6-left-d3d-right.png'),640,180,[b''.join(pixel(x,y) for x in range(640)) for y in range(180)])
