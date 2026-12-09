"""Exercise the same native callback and BC7 mip with the two existing source fixtures, entirely in scratch."""
from pathlib import Path
import subprocess,sys,os,struct,hashlib,json
d=Path(__file__).resolve().parent
baseMSL,ray,raster,work=map(Path,sys.argv[1:]);work.mkdir(parents=True,exist_ok=False)
s=baseMSL.read_text();assert hashlib.sha256(baseMSL.read_bytes()).hexdigest()=='69d3a632445c4074ec54f454fb13393a1b0ce97b19695323ebec37b2af285c57'
def cmd(*a):subprocess.run(list(map(str,a)),check=True)
p=work/'Alpha.metal';p.write_text(s[:s.index('[[ early_fragment_tests ]]')]+(d/'NativeAlpha.metal.inc').read_text()+(d/'AlphaProbe.metal.inc').read_text())
cmd('xcrun','metal','-std=metal3.0','-c',p,'-o',work/'Alpha.air');cmd('xcrun','metallib',work/'Alpha.air','-o',work/'Alpha.metallib')
s=Path('platform/mac-film-ray-query/metal.mm').read_text()  # Retain the original dispatches for the paired reference.
s=s.replace('sd.maxAnisotropy=16;', 'sd.supportArgumentBuffers=YES;sd.maxAnisotropy=16;')
anchor='        for(NSString* name in @[@"CSAmbient",@"CSShadow"])';assert s.count(anchor)==1
s=s.replace(anchor,(d/'probe-encode.inc').read_text()+'\n'+anchor)
p=work/'verify.mm';p.write_text(s);cmd('xcrun','clang++','-fobjc-arc','-O2','-std=c++20',p,'-framework','Foundation','-framework','Metal','-o',work/'verify')
os.environ['BOO_NATIVE_PROBE']=str(work/'Alpha.metallib');rows=[]
for case in ['cut29','cut36']:
 folder=work/case
 cmd('python3','platform/mac-film-ray-query/pack.py',raster/case,'assets',folder)
 cmd(work/'verify',ray,raster/'raster.metallib',folder)
 for mask in (1,2):
  raw=(folder/f'native-{mask}.bin').read_bytes(); pair=list(struct.iter_unpack('<ff',raw));row=dict(case=case,mask=mask,rays=len(pair))
  for i,name in enumerate(['CSShadow','CSAmbient']):
   base=(folder/f'metal-{name}-{mask}.bin').read_bytes();actual=b''.join(raw[j+i*4:j+i*4+4] for j in range(0,len(raw),8))
   assert len(base)==len(actual);f=lambda b:[x[0] for x in struct.iter_unpack('<f',b)];x,y=f(actual),f(base)
   row[name]={'originalHits':sum(z>0 for z in y),'nativeHits':sum(z>0 for z in x),'differentFloats':sum(a!=b for a,b in zip(x,y)),'maxAbsolute':max(abs(a-b) for a,b in zip(x,y)),'bitExact':base==actual}
  rows.append(row)
(work/'alpha.json').write_text(json.dumps(rows,indent=2)+'\n')
assert all(z['CSShadow']['bitExact'] and z['CSAmbient']['bitExact'] for z in rows),rows
