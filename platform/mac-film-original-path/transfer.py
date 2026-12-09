#!/usr/bin/env python3
import pathlib,tarfile,sys
work,ray,raster=map(pathlib.Path,sys.argv[1:]);here=pathlib.Path(__file__).resolve().parent;root=here.parents[1]
with tarfile.open(work/'inputs.tar','w') as tar:
 def add(p,n):tar.add(p,arcname=n)
 for name in ['PSRay','PSRayCutout','PSRaySky']:add(ray/(name+'.dxil'),'out/'+name+'.dxil')
 add(root/'assets/shaders','shaders');add(here/'windows.bat','windows.bat')
 add(here.parent/'mac-film-ray-frame/acceleration-d3d.inc','acceleration-d3d.inc')
 add(here.parent/'mac-film-shader-batch/check-textures.ps1','check-textures.ps1')
 for f in ['windows.cpp','cases.txt','texture-hashes.json']:add(work/f,f)
 for name in (work/'cases.txt').read_text().splitlines():
  for file in ['cut.tag','orchid-scene.bin']:
   p=work/name/file
   if p.exists():add(p,name+'/'+file)
 for geom,base in [('orchid',raster),('cut29',raster/'cut29')]:
  for file in ['vertices','indices','counts','instances','offsets']:
   f='orchid-'+file+'.bin';add(base/f,geom+'/'+f)
