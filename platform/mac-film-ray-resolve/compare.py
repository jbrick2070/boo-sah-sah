"""Require spatial, energy, hardware-depth, masked composition and stationary history agreement."""
import json,math,struct,sys
from pathlib import Path
w=Path(sys.argv[1]); out=Path(sys.argv[2]); rows=[]
def image(path,fmt='<4e'): return list(struct.iter_unpack(fmt,(w/path).read_bytes()))
def half(x): return struct.unpack('<e',struct.pack('<e',x))[0]
def pct(a,f): return sorted(a)[int((len(a)-1)*f)]
bg=image('background.bin');ref=[]
for seed in range(3):
    def geom(k,j,fmt='<4e'): return image(f'{k}{seed}/metal-{j}.bin',fmt)
    for j in (1,7,8): assert (w/f'full{seed}/metal-{j}.bin').read_bytes()==(w/f'split{seed}/metal-{j}.bin').read_bytes()
    full,base,diff,spec,mod,z=geom('full',0),geom('split',0),geom('split',3),geom('split',4),geom('split',5,'<3If'),geom('split',8,'<f')
    raw,spatial,held,sample=[image(f'{i}{seed}.bin') for i in ('raw','spatial','held','sample')]
    reference=[];count=0;filtered=0;difference=[];extra=[];energy=[];cpu=[]
    for i,(f,b,d,s,m) in enumerate(zip(full,base,diff,spec,mod)):
        assert (b[3]==1)==(z[i][0]<1) and b[3]==f[3]
        covered=b[3]==1;eligible=m[3]<500
        if not covered:
            assert raw[i]==spatial[i]==held[i]==bg[i] and m[3]==600000 and not eligible
        elif not eligible:
            assert raw[i]==spatial[i]==f==b
        else:
            count+=1
            weights=struct.unpack('<6e',struct.pack('<3I',m[0]&~0x8000,m[1],m[2]))
            for k in range(3):
                light=d[k]*weights[k]+s[k]*weights[3+k]
                cpu.append(abs(raw[i][k]-half(b[k]+light)))
                difference.append(abs(raw[i][k]-f[k]));extra.append(light);energy.append(f[k])
            filtered+=spatial[i]!=raw[i]
        rgba=sample[i];lum=sum(x*c for x,c in zip(rgba,(.2126,.7152,.0722)))
        p=tuple(x*min(1,48/lum) if lum>0 and k<3 else x for k,x in enumerate(rgba))
        reference.append(tuple((x*seed+y)/(seed+1) for x,y in zip(ref[i],p)) if seed else p)
        if covered:
            expected=reference[-1]
            for x,y in zip(expected,held[i]):
                unit=2**max(-24,math.floor(math.log2(abs(x)))-10) if x else 2**-24
                assert abs(half(x)-y)<=2*unit
        assert all(math.isfinite(x) for x in (*raw[i],*held[i],*spatial[i]))
    ref=reference
    assert count>180 and filtered>100 and max(difference)<.001 and max(cpu)<=.001 and sum(extra)>100*sum(difference)
    rows.append(dict(seed=seed,covered=sum(p[3]==1 for p in base),untouched=sum(p[3]==0 for p in base),
        eligible=count,spatial_changed=filtered,raw_vs_fullylit_mean_abs=sum(difference)/len(difference),
        raw_vs_fullylit_max_abs=max(difference),cpu_recombination_max_abs=max(cpu),
        double_add_wrong_mean_absolute=sum(extra)/len(extra),held_vs_single_changed_over_0_003=sum(
        max(abs(x-y) for x,y in zip(p[:3],q[:3]))>.003 for p,q,s in zip(held,sample,base) if s[3])))
assert (w/'seek.bin').read_bytes()==(w/'first2.bin').read_bytes()
assert rows[-1]['held_vs_single_changed_over_0_003']>50
out.parent.mkdir(exist_ok=True,parents=True);out.write_text(json.dumps({'scene':'105s original orchid High path, 320x180, Apple M6','seeds':rows,'shader_and_packet_sha256':json.loads((w/'source.json').read_text())},indent=2)+'\n')
print('PASS full shader vs split energy, per-channel CPU recombination, held history and seek, zero writes outside geometry, identical D32/distance/focus')
print(json.dumps(rows[-1]))
