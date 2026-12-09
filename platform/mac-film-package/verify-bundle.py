#!/usr/bin/env python3
"""Audit a local experimental bundle and optionally run its headless smoke test."""
import argparse,hashlib,json,os,pathlib,subprocess,sys
HERE=pathlib.Path(__file__).resolve().parent

def sha(path):
 h=hashlib.sha256()
 with path.open('rb') as f:
  for chunk in iter(lambda:f.read(1024*1024),b''):h.update(chunk)
 return h.hexdigest()

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('app',type=pathlib.Path);p.add_argument('--render',action='store_true');p.add_argument('--source',action='store_true',help='exercise opt-in bundled source shaders; implies --render');args=p.parse_args()
 app=args.app.expanduser().absolute();resources=app/'Contents/Resources'
 if (resources/'asset-root.txt').exists():raise RuntimeError('Checkout asset marker must not be present')
 manifest=json.loads((resources/'asset-manifest.json').read_text());entries=manifest['assets'];shaderEntries=manifest.get('optional_source_shaders',{})
 expected={x.strip() for x in (HERE/'assets.txt').read_text().splitlines() if x.strip() and not x.startswith('#')}
 if set(entries)!=expected:raise RuntimeError('Bundled asset list differs from package manifest')
 if set(shaderEntries) not in (set(),{'raster.metallib','metal-bindings.json'}):raise RuntimeError('Unexpected optional source shaders')
 for sub,record in [('assets',entries),('original-shaders',shaderEntries)]:
  base=resources/sub
  paths=list(base.rglob('*')) if base.exists() else []
  if any(p.is_symlink() for p in paths):raise RuntimeError('Symlink in bundled asset directory')
  actual={str(p.relative_to(base)) for p in paths if p.is_file()}
  if actual!=set(record):raise RuntimeError('Unexpected or missing bundled files: '+sub)
  for name,item in record.items():
   file=base/name
   if file.stat().st_size!=item['bytes'] or sha(file)!=item['sha256']:raise RuntimeError('Bundled file digest differs: '+name)
 subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True)
 print(f'PASS signature and {len(entries)} original asset digests; {len(shaderEntries)} optional source shader files',flush=True)
 if args.render or args.source:
  env={'HOME':os.path.expanduser('~'),'PATH':'/usr/bin:/bin:/usr/sbin:/sbin'}
  if args.source:
   if not shaderEntries:raise RuntimeError('This package has no bundled source shader build')
   env.update(BOO_USE_BUNDLED_ORIGINAL='1',BOO_ORIGINAL_CITY='1',BOO_ORIGINAL_GLASS='1')
  subprocess.run([str(app/'Contents/MacOS/FilmPlayer'),'--verify-bundle'],cwd='/',env=env,check=True)
if __name__=='__main__':
 try:main()
 except (OSError,ValueError,KeyError,RuntimeError,subprocess.CalledProcessError) as error:print('BUNDLE AUDIT FAILED:',error,file=sys.stderr);sys.exit(1)
