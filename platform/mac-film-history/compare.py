#!/usr/bin/env python3
"""Validate GPU readbacks, stationary history math and spatial controls with standard Python."""
import hashlib, json, math, pathlib, re, struct, sys
from itertools import chain

here = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent.parent / "tools"))
from compare_captures import write_png

work, batch, out = map(pathlib.Path, sys.argv[1:])
out.mkdir(parents=True, exist_ok=True)
def image(path): return list(struct.iter_unpack("<4e", path.read_bytes()))
def half(x): return struct.unpack("<e", struct.pack("<e", x))[0]
def gpu(api, name): return image(work / f"{api}-{name}.bin")
def check(ok, reason):
    if not ok: raise ValueError(reason)
def clamp(p):
    lum = sum(v * c for v,c in zip(p, (.2126, .7152, .0722)))
    scale = 48 / lum if lum > 48 else 1
    return (*[v * scale for v in p[:3]], p[3])
def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()

cases = [line.split() for line in (work/'inputs/cases.txt').read_text().splitlines()]
check(len(cases)==24 and len(set(k[0] for k in cases))==24,"Expected 24 distinct images")
report = {"device_pair":[(work/"metal-device.txt").read_text().strip(),re.search(r"^Reference GPU: (.+)$",(work/"windows-log.txt").read_text(),re.M)[1].strip()],
          "images":{}, "controls":{}, "history":{}, "source":{}}
for row in cases:
    name,route,w,h = row[:4]
    a,b=gpu("metal",name),gpu("d3d",name)
    check(len(a)==len(b)==int(w)*int(h) and all(math.isfinite(v) for v in chain.from_iterable(chain(a,b))),name+" invalid output")
    err=sorted(abs(x-y) for p,q in zip(a,b) for x,y in zip(p[:3],q[:3]))
    alpha=max(abs(p[3]-q[3]) for p,q in zip(a,b))
    stats={"pixels":len(a),"rgb_mean_abs":sum(err)/len(err),"rgb_p99_abs":err[int(.99*(len(err)-1))],"rgb_max_abs":err[-1],"alpha_max_abs":alpha}
    report["images"][name]=stats
    check(alpha<=.001 and stats["rgb_mean_abs"]<=.00012 and err[-1]<=(.001 if name.startswith("film") else .005),name+" cross-GPU error")
for api in ("metal","d3d"):
    hist=[]
    max_error=0;max_ulp=0
    for row in cases:
        name,route=row[:2];n=int(row[9]);path=work/'inputs'/name
        pixels=gpu(api,name)
        if route=='S':
            check(all(p[3]==q[3] for p,q in zip(pixels,image(path/'hdr'))),name+" additive resolve changed alpha")
            continue
        frame=image(path/'hdr') if route=='A' else gpu(api,'filmsp'+name[-1])
        current=list(map(clamp,frame))
        if n: hist=[tuple((u*n+v)/(n+1) for u,v in zip(old,new)) for old,new in zip(hist,current)]
        else: hist=current
        for desired,actual in zip(hist,pixels):
            for x,y in zip(desired,actual):
                e=abs(half(x)-y)
                unit=2**max(-24, math.floor(math.log2(abs(x))) - 10) if x else 2**-24
                max_error=max(max_error,e);max_ulp=max(max_ulp,e/unit)
        check(max_ulp<=2.01,api+" CPU temporal mismatch at "+name)
    def pixel(n,x,y): return gpu(api,n)[y*64+x]
    flat,depth,normal,mirror=(pixel(n,31,15) for n in ('flat','depth','normal','mirror'))
    check(flat[0]>depth[0]+1 and flat[1]>depth[1]+1 and depth==normal==(.625,.75,.875,.75),"depth/normal edge leaked")
    check(abs(mirror[0]-flat[0])<.003 and mirror[1]==.75,"mirror specular edge was blurred")
    center,protected,unclamped=(pixel(n,18,18) for n in ('center','protected','flat'))
    check(protected==unclamped and center[0]<protected[0]*.4 and center[1]<protected[1]*.4,"firefly protection")
    check(all(p==(.25,.125,.375,.75) for p in gpu(api,'far')),"far background changed")
    for p,d,s in zip(gpu(api,'bypass'),image(work/'inputs/bypass/diffuse'),image(work/'inputs/bypass/specular')):
        check(p==(*(half(f+g+h) for f,g,h in zip((.25,.125,.375),d,s)),.75),"zero spatial scale modified radiance")
    # Deliberately reuse a stale identity while the synthetic bright stripe moves.
    stripe=pixel('hold1',2,0)[0];present=image(work/'inputs/hold1/hdr')[2][0]
    check(stripe>present+4,"Expected stale-input ghosting negative control")
    seed0=gpu(api,"filmsp0");seed2=gpu(api,"filmsp2");avg3=gpu(api,"film2")
    changed=sum(max(abs(x-y) for x,y in zip(p[:3],q[:3]))>.003 for p,q in zip(seed0,seed2))
    reduced=sum(max(abs(x-y) for x,y in zip(p[:3],q[:3]))>.003 for p,q in zip(seed2,avg3))
    check(min(changed,reduced)>40,"film samples have insufficient variation")
    report["controls"][api]={"flat_edge_red":flat[0],"depth_edge_red":depth[0],"opposed_normal_edge_red":normal[0],
      "clamped_hotspot_red":center[0],"protected_hotspot_red":protected[0],"stale_stripe_old_new_blend_red":stripe,
      "current_stripe_red":present,"changed_pixels_between_samples_over_0.003":changed,"third_sample_vs_history_pixels_over_0.003":reduced}
    report["history"][api]={"cpu_half_reference_max_absolute":max_error,"cpu_half_reference_max_ULP":max_ulp}
provenance=json.loads((batch/'out/provenance.json').read_text(encoding='utf-8-sig'))
report["source"]={"m2_mesh_hlsl":provenance["inputs"]["m2_mesh.hlsl"],"stage_outputs":provenance["outputs"],
                 "metallib":sha(batch/'build/history.metallib'),"film_diffuse_inputs":[sha(work/f'inputs/film{i}/diffuse') for i in range(3)]}
(out/'comparison.json').write_text(json.dumps(report,indent=2)+'\n')
single=gpu("metal","filmsp2");history=gpu("metal","film2")
rows=[]
def encode(v): return min(255,round(255*(1-math.exp(-max(0,v)))**(1/2.2)))
for y in range(0,108):
    row=bytearray()
    for mode in range(3):
        for x in range(143,185):
            a,b=single[y*320+x],history[y*320+x]
            p=(a,b,[16*abs(v-u) for v,u in zip(a,b)])[mode]
            row.extend(bytes(encode(v) for v in p[:3])*2)
    rows.extend((row,row))
write_png(out/'orchid.png',252,216,rows)
print("PASS paired images, independent CPU progressive weights/clamp, depth/normals/roughness, alpha, false-stationarity control")
print(json.dumps({"film2":report["images"]["film2"],"controls":report["controls"]["metal"],"cpu":report["history"]},indent=2))
