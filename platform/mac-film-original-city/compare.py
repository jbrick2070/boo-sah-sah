#!/usr/bin/env python3
"""Compare identical city inputs in linear HDR and scene distance."""
import json,math,pathlib,statistics,struct,sys
p=pathlib.Path(sys.argv[1]);n=320*180
def read(name,fmt,count):
    data=(p/name).read_bytes(); assert len(data)==count*struct.calcsize(fmt),f'{name} size mismatch'
    values=[x[0] for x in struct.iter_unpack('<'+fmt,data)];assert all(map(math.isfinite,values)),f'{name} nonfinite'
    return values
def stats(x):
    x=sorted(x);return {'mean':statistics.mean(x),'p99':x[int(.99*(len(x)-1))],'max':x[-1]}
md=read('orchid-distance.r32f','f',n);wd=read('d3d-distance.r32f','f',n);assert wd==read('d3d-dof.r32f','f',n)
mc=read('orchid-beauty.rgb32f','f',n*3);wc=read('d3d.rgba16f','e',n*4)
shared=[i for i in range(n) if md[i]>0 and wd[i]>0]; mismatch=sum((a>0)!=(b>0) for a,b in zip(md,wd));assert len(shared)>500
same=[i for i in shared if abs(md[i]-wd[i])<.01]; assert same
result={'metal_pixels':sum(x>0 for x in md),'d3d_pixels':sum(x>0 for x in wd),'common_pixels':len(shared),'coverage_disagreement':mismatch,'coverage_iou':len(shared)/(len(shared)+mismatch),'same_surface_fraction':len(same)/len(shared),'distance':stats([abs(md[i]-wd[i]) for i in shared]),'linear_hdr_rgb':stats([abs(mc[3*i+k]-wc[4*i+k]) for i in shared for k in range(3)]),'same_surface_rgb':stats([abs(mc[3*i+k]-wc[4*i+k]) for i in same for k in range(3)])}
result['pixels_rgb_error_above_0_05']=sum(max(abs(mc[3*i+k]-wc[4*i+k]) for k in range(3))>.05 for i in shared)
result['pixels_distance_error_above_0_01']=sum(abs(md[i]-wd[i])>.01 for i in shared)
# Narrow guards for these 320x180 fixtures. Report maxima rather than hide edge disagreements.
assert result['coverage_disagreement']<=8 and result['same_surface_fraction']>=.995,'City coverage/surface mismatch'
assert result['distance']['p99']<.001 and result['distance']['max']<.1,'City distance mismatch'
assert result['linear_hdr_rgb']['mean']<.003 and result['linear_hdr_rgb']['p99']<.02 and result['linear_hdr_rgb']['max']<.55,'City HDR mismatch'
(p/'city-comparison.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result,indent=2))
