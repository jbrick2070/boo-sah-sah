"""Build a fragment variant valid for one checked uniform recipe. Preserve layout/resources."""
from pathlib import Path
import subprocess,sys,hashlib,json
s=Path(sys.argv[1]).read_text();out=Path(sys.argv[2]);out.mkdir(exist_ok=True)
assert hashlib.sha256(Path(sys.argv[1]).read_bytes()).hexdigest()=="69d3a632445c4074ec54f454fb13393a1b0ce97b19695323ebec37b2af285c57", "Unverified translated shader"
flags=0x01099010
assert s.count('[[ early_fragment_tests ]] fragment PSMain_out PSMain(')==1
terms={'Scene.interFlags':f'{flags}u','Scene.canonical':'1u','Scene.accumFrame':'0u'}
hist={}
for term,literal in terms.items():
 hist[term]=s.count(term);assert hist[term]>0;s=s.replace(term,'('+literal+')')
p=out/'variant.metal';p.write_text(s)
subprocess.run(['xcrun','metal','-std=metal3.0','-c',p,'-o',out/'variant.air'],check=True)
subprocess.run(['xcrun','metallib',out/'variant.air','-o',out/'variant.metallib'],check=True)
(out/'recipe.json').write_text(json.dumps({'fields':terms,'references':hist,'originalMSL':hashlib.sha256(Path(sys.argv[1]).read_bytes()).hexdigest(),'variantSHA256':hashlib.sha256((out/'variant.metallib').read_bytes()).hexdigest()},indent=2)+'\n')
