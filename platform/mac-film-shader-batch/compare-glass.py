#!/usr/bin/env python3
"""Compare native and identical snapshot replay paths before postprocessing."""
import importlib.util, json, math, pathlib, statistics, struct, sys
root=pathlib.Path(sys.argv[1]);case=sys.argv[2] if len(sys.argv)>2 else "glass";pane=case=="pane"
width,height=320,180
def require(b,msg):
    if not b: raise ValueError(msg)
def data(name,fmt):
    raw=(root/name).read_bytes();require(len(raw)==width*height*struct.calcsize(fmt),name+' length changed')
    out=list(struct.iter_unpack('<'+fmt,raw));require(all(math.isfinite(v) for row in out for v in row),name+' nonfinite')
    return out
def scalar(n):return [v[0] for v in data(n,'f')]
def stats(values):
    d=sorted(values);return dict(mean=statistics.mean(d),p99=d[int(.99*len(d))],max=d[-1])
def metrics(a,b,mask):return stats(abs(a[i][c]-b[i][c]) for i in mask for c in range(3))
md=scalar('orchid-distance.r32f');wd=scalar('d3d-distance.r32f')
m0=scalar('snapshot.r32f');w0=scalar('d3d-base.r32f')
mc=data('orchid-beauty.rgb32f','3f');wc=data('d3d.rgba16f','4e')
mb=data('snapshot.rgba16f','4e');wb=data('d3d-base.rgba16f','4e')
fc=data('fixed-d3d.rgba16f','4e');mr=data('reject.rgb32f','3f');wr=data('reject-d3d.rgba16f','4e')
require(wd==scalar('fixed-d3d-distance.r32f')==scalar('reject-d3d-distance.r32f'),'Specifying a different snapshot moved geometry')
mDof=scalar('metal-dof.r32f');wDof=scalar('d3d-dof.r32f');fDof=scalar('fixed-d3d-dof.r32f')
if not pane: require(md==mDof and wd==wDof,'Curved material DOF changed')
maskM={i for i in range(len(md)) if md[i]<m0[i]-.001}
maskW={i for i in range(len(wd)) if wd[i]<w0[i]-.001};common=sorted(maskM & maskW)
require(len(common)>100,'Trivial glass coverage')
for ds,back,color,bcolor in [(md,m0,mc,mb),(wd,w0,wc,wb)]:
    require(all(0<d<=bg+.001 for d,bg in zip(ds,back)),'Glass behind its source background')
    for i,(d,bg) in enumerate(zip(ds,back)):
        if d==bg: require(color[i][:3]==bcolor[i][:3],'Background modified on a depth-preserving pixel')
opaque=sum(m0[i]<3199 and w0[i]<3199 for i in common)
require(case=='policeInside' or opaque>=5,'No opaque geometry behind the curved glass')
response=lambda a,b:sum(sum(abs(a[i][c]-b[i][c]) for c in range(3))>.005 for i in common)
result=dict(metal_glass=len(maskM),d3d_glass=len(maskW),coverage_disagreement=len(maskM^maskW),common_glass=len(common),common_over_opaque=opaque,
            native_snapshot_rgb=metrics(mb,wb,common),native_final_rgb=metrics(mc,wc,common),identical_snapshot_rgb=metrics(mc,fc,common),
            rejected_snapshot_rgb=metrics(mr,wr,common),distance=stats(abs(md[i]-wd[i]) for i in common),
            metal_rejection_changed=response(mc,mr),d3d_rejection_changed=response(fc,wr))
if pane:
    require(all(mDof[i]==m0[i] for i in maskM),'Metal failed to preserve background focus distance')
    require(all(wDof[i]==w0[i] for i in maskW),'D3D failed to preserve background focus distance')
    require(all(fDof[i]==max(m0[i],wd[i]) for i in maskW),'Identical-snapshot D3D replay lost the supplied focus distance')
    require(scalar('reject-dof.r32f')==md and scalar('reject-d3d-dof.r32f')==wd,'Rejected near depth did not fall back to the pane surface')
    result['metal_focus_behind']=sum(mDof[i]>md[i] for i in maskM)
    result['d3d_focus_behind']=sum(wDof[i]>wd[i] for i in maskW)
if case in ("canopy","crystal","police","policeInside"):
    x0,y0,x1,y1=struct.unpack("<4I",(root/"orchid-glass-box.bin").read_bytes())
    area=(x1-x0)*(y1-y0)
    require(0<=x0<x1<=width and 0<=y0<y1<=height and (area==width*height or area*100<=width*height*60),"Bad source copy rectangle")
    for n in ("d3d.rgba16f","d3d-dof.r32f","d3d-distance.r32f","d3d-depth.d32f"):
        require((root/n).read_bytes()==(root/("crop-"+n)).read_bytes(),"D3D cropped copy changed "+n)
    cd=scalar("crop-d3d-base.r32f"); cc=data("crop-d3d-base.rgba16f","4e")
    for i in range(width*height):
        inside=x0<=i%width<x1 and y0<=i//width<y1
        require(cd[i]==(w0[i] if inside else -7) and cc[i]==(wb[i] if inside else (9,9,9,9)),"D3D copy extent mismatch")
    result["copy_rect"]=[x0,y0,x1,y1];result["copied_pixels"]=area
    result["cropped_output_exact"]=True
if case in ("police","policeInside"):
    dm=scalar("one-distance.r32f");dw=scalar("one-d3d-distance.r32f")
    am={i for i in range(len(md)) if abs(md[i]-dm[i])>.00001};aw={i for i in range(len(wd)) if abs(wd[i]-dw[i])>.00001}
    if case=="policeInside":require(len(am&aw)>100,"Back face control not exercised")
    require(len(am^aw)<10,"Back face coverage differs between GPUs")
    result["two_sided_depth_changes_metal"]=len(am);result["two_sided_depth_changes_d3d"]=len(aw)
print(json.dumps(result,indent=2));(root/'glass-comparison.json').write_text(json.dumps(result,indent=2)+'\n')
require(result['coverage_disagreement']<=8 and result['distance']['p99']<.001 and result['distance']['max']<.02,'Glass coverage or distance mismatch')
for key in ('native_final_rgb','identical_snapshot_rgb','rejected_snapshot_rgb'):
    d=result[key];require(d['mean']<.005 and d['p99']<.04 and d['max']<.20,'Glass shading mismatch in '+key)
require(min(result['metal_rejection_changed'],result['d3d_rejection_changed'])>=25,'Snapshot rejection had no effect')
spec=importlib.util.spec_from_file_location('capture',pathlib.Path(__file__).resolve().parents[2]/'tools/compare_captures.py')
w=importlib.util.module_from_spec(spec);sys.dont_write_bytecode=True;spec.loader.exec_module(w)
def mapped(c):
    c=max(0,c);return round(255*(c/(1+c))**(1/2.2))
# Three views of the full frame: before glass, Mac after, D3D after.
w.write_png(root/'glass-snapshot-m6-d3d.png',width*3,height,[
    b''.join(bytes(mapped(c) for c in src[y*width+x][:3]) for src in (mb,mc,wc) for x in range(width)) for y in range(height)])
