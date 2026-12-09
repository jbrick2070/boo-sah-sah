#!/usr/bin/env python3
"""Audit a local experimental bundle and optionally run its headless smoke test."""
import argparse,hashlib,json,os,pathlib,subprocess,sys
sys.dont_write_bytecode=True
import ray_payload,resolve_payload
HERE=pathlib.Path(__file__).resolve().parent

def sha(path):
 h=hashlib.sha256()
 with path.open('rb') as f:
  for chunk in iter(lambda:f.read(1024*1024),b''):h.update(chunk)
 return h.hexdigest()

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('app',type=pathlib.Path);p.add_argument('--render',action='store_true');p.add_argument('--source',action='store_true',help='exercise opt-in bundled source shaders; implies --render');p.add_argument('--rays',action='store_true',help='verify partial ray shading offscreen using bundled original shaders');p.add_argument('--resolve',action='store_true',help='verify bundled spatial resolve; implies --rays');args=p.parse_args()
 if args.resolve:args.rays=True
 app=args.app.expanduser().absolute();resources=app/'Contents/Resources'
 if (resources/'asset-root.txt').exists():raise RuntimeError('Checkout asset marker must not be present')
 manifest=json.loads((resources/'asset-manifest.json').read_text());entries=manifest['assets'];shaderEntries=manifest.get('optional_source_shaders',{})
 expected={x.strip() for x in (HERE/'assets.txt').read_text().splitlines() if x.strip() and not x.startswith('#')}
 if set(entries)!=expected:raise RuntimeError('Bundled asset list differs from package manifest')
 if set(shaderEntries) not in (set(),{'raster.metallib','metal-bindings.json'}):raise RuntimeError('Unexpected optional source shaders')
 rayEntries=manifest.get('optional_ray_shaders',{})
 if rayEntries and (set(rayEntries)!=set(ray_payload.RAY_FILES) or not shaderEntries):raise RuntimeError('Unexpected optional ray payload or missing source shaders')
 if rayEntries:ray_payload.validate(resources/'original-ray-shaders')
 resolveEntries=manifest.get('optional_resolve_shaders',{})
 if args.resolve and not resolveEntries:raise RuntimeError('This package has no bundled resolve payload')
 if resolveEntries:
  if not rayEntries or set(resolveEntries)!=set(resolve_payload.FILES):raise RuntimeError('Unexpected optional resolve payload or missing ray shaders')
  resolve_payload.validate(resources/'original-resolve-shaders')
 for sub,record in [('assets',entries),('original-shaders',shaderEntries),('original-ray-shaders',rayEntries),('original-resolve-shaders',resolveEntries)]:
  base=resources/sub
  paths=list(base.rglob('*')) if base.exists() else []
  if base.is_symlink() or any(p.is_symlink() for p in paths):raise RuntimeError('Symlink in bundled asset directory')
  actual={str(p.relative_to(base)) for p in paths if p.is_file()}
  if actual!=set(record):raise RuntimeError('Unexpected or missing bundled files: '+sub)
  for name,item in record.items():
   file=base/name
   if file.stat().st_size!=item['bytes'] or sha(file)!=item['sha256']:raise RuntimeError('Bundled file digest differs: '+name)
 subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True)
 print(f'PASS signature and {len(entries)} original asset digests; {len(shaderEntries)} source and {len(rayEntries)} ray shader files; {len(resolveEntries)} resolve resources',flush=True)
 if args.render or args.source or args.rays:
  env={'HOME':os.path.expanduser('~'),'PATH':'/usr/bin:/bin:/usr/sbin:/sbin'}
  if args.source or args.rays:
   if not shaderEntries:raise RuntimeError('This package has no bundled source shader build')
   env.update(BOO_USE_BUNDLED_ORIGINAL='1',BOO_ORIGINAL_CITY='1',BOO_ORIGINAL_GLASS='1')
  mode='--verify-bundle'
  if args.rays:
   if not rayEntries:raise RuntimeError('This package has no bundled ray shader build')
   mode='--verify-bundled-rays'
   env.update(BOO_ALLOW_PARTIAL_RAY_SCENE='1',BOO_ORIGINAL_LIVE_SCENE='1',BOO_ORIGINAL_PRACTICAL_LIGHTS='0')
  subprocess.run([str(app/'Contents/MacOS/FilmPlayer'),mode],cwd='/',env=env,check=True)
  if args.rays:subprocess.run([str(app/'Contents/MacOS/FilmPlayer'),mode],cwd='/',env=dict(env,BOO_ORIGINAL_PRACTICAL_LIGHTS='1',BOO_ORIGINAL_PATH_LEVEL='3'),check=True)
  if args.resolve:
   subprocess.run([str(app/'Contents/MacOS/FilmPlayer'),mode],cwd='/',env=dict(env,BOO_USE_BUNDLED_RESOLVE='1',BOO_ORIGINAL_PATH_LEVEL='3'),check=True)
if __name__=='__main__':
 try:main()
 except (OSError,ValueError,KeyError,RuntimeError,subprocess.CalledProcessError) as error:print('BUNDLE AUDIT FAILED:',error,file=sys.stderr);sys.exit(1)
