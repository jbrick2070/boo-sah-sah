"""Display the captured ray fragment coverage and HDR before resolve/glass. Does not change shader data."""
import math,struct,sys,subprocess,tempfile,json
from pathlib import Path
packet,out=map(Path,sys.argv[1:]);out.mkdir(parents=True,exist_ok=True);m=json.loads((packet/'meta.json').read_text());w,h=m['width'],m['height'];panel=bytearray(w*2*h*3)
for i,(r,g,b,a) in enumerate(struct.iter_unpack('<4e',(packet/'metal-0.rgba16f').read_bytes())):
 x,y=i%w,i//w
 def put(x,y,c):
  off=3*(y*w*2+x);panel[off:off+3]=bytes(c)
 def display(v):
  if not math.isfinite(v):return 255
  v=max(0,v);return round(255*(v/(1+v))**(1/2.2))
 put(x,y,[255 if a>0.5 else 0]*3);put(x+w,y,[display(v) for v in (r,g,b)])
with tempfile.TemporaryDirectory() as td:
 p=Path(td)/'inspect.ppm';p.write_bytes(f'P6\n{w*2} {h}\n255\n'.encode()+panel)
 subprocess.run(['cwebp','-quiet','-q','88',p,'-o',out/'m6-ray-coverage-base.webp'],check=True)
