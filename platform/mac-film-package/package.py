#!/usr/bin/env python3
"""Build a self-contained *experimental* local player, without replacing an app."""
import argparse,hashlib,json,os,pathlib,shutil,subprocess,sys,tempfile
sys.dont_write_bytecode=True
import ray_payload,resolve_payload
HERE=pathlib.Path(__file__).resolve().parent; ROOT=HERE.parent.parent

def sha(path):
 h=hashlib.sha256()
 with path.open('rb') as f:
  for chunk in iter(lambda:f.read(1024*1024),b''):h.update(chunk)
 return h.hexdigest()

def run(*args,**kwargs):
 print('+', ' '.join(str(a) for a in args),flush=True)
 subprocess.run([str(a) for a in args],check=True,**kwargs)

def install_new(staged,output):
 # Atomic mkdir reserves the final name without ever replacing an existing app.
 # The contents were already verified at a different path on this filesystem.
 if {p.name for p in staged.iterdir()}!={'Contents'}:raise RuntimeError('Unexpected staged app root contents')
 output.mkdir()
 try:os.rename(staged/'Contents',output/'Contents')
 except BaseException:
  output.rmdir()
  raise

def main():
 parser=argparse.ArgumentParser(description=__doc__)
 parser.add_argument('output',type=pathlib.Path,help='new .app path; existing paths are never replaced')
 parser.add_argument('--source-shaders',type=pathlib.Path,help='optional verified original shader build to copy into the bundle')
 parser.add_argument('--ray-shaders',type=pathlib.Path,help='include the original ray receiver; requires --source-shaders. Runtime remains opt-in.')
 parser.add_argument('--resolve-shaders',type=pathlib.Path,help='optional source spatial resolve build, requires --ray-shaders. Runtime remains opt-in.')
 parser.add_argument('--estimate',action='store_true',help='only validate source inputs and report disk budget')
 args=parser.parse_args();output=args.output.expanduser().absolute();parent=output.parent
 if output.suffix!='.app' or not parent.is_dir():raise SystemExit('Output must be a new .app in an existing directory')
 if os.path.lexists(output):raise SystemExit('Refusing to replace an existing output path')
 entries=[line.strip() for line in (HERE/'assets.txt').read_text().splitlines() if line.strip() and not line.startswith('#')]
 if len(set(entries))!=len(entries):raise SystemExit('Duplicate asset path')
 assets=[]
 for name in entries:
  rel=pathlib.PurePosixPath(name)
  if rel.is_absolute() or '..' in rel.parts or len(rel.parts)!=2:raise SystemExit('Invalid asset path: '+name)
  source=ROOT/'assets'/name
  if source.is_symlink() or not source.is_file():raise SystemExit('Missing original asset: '+name)
  assets.append((name,source))
 shaders=[]
 if args.source_shaders:
  for name in ('raster.metallib','metal-bindings.json'):
   file=args.source_shaders.expanduser()/name
   if file.is_symlink() or not file.is_file():raise SystemExit('Missing source shader: '+str(file))
   shaders.append((name,file))
 rays=[]
 if args.ray_shaders:
  if not shaders:raise SystemExit('--ray-shaders requires --source-shaders')
  try:rays=ray_payload.validate(args.ray_shaders.expanduser())
  except (ValueError,OSError) as error:raise SystemExit(str(error))
 resolve=[]
 if args.resolve_shaders:
  if not rays:raise SystemExit('--resolve-shaders requires --ray-shaders')
  try:resolve=resolve_payload.validate(args.resolve_shaders.expanduser())
  except (ValueError,OSError) as error:raise SystemExit(str(error))
 size=sum(p.stat().st_size for _,p in assets+shaders+rays+resolve)
 # The staging copy, compiler/intermediates and a further reserve all share
 # the output filesystem. Refuse early rather than fill a nearly full disk.
 required=size*2+768*1024*1024
 stat=os.statvfs(parent);available=stat.f_bavail*stat.f_frsize
 print(f'{len(assets)} original assets and {len(shaders)+len(rays)+len(resolve)} optional shader files: {size/1048576:.1f} MiB; reserve {required/1048576:.1f} MiB; available {available/1048576:.1f} MiB',flush=True)
 if available<required:raise SystemExit('Insufficient free space for isolated build and reserve')
 if args.estimate:return
 with tempfile.TemporaryDirectory(prefix='.boo-film-package-',dir=parent) as stageName:
  stage=pathlib.Path(stageName);tmp=stage/'build-tmp';tmp.mkdir();app=stage/'initial'/'Boo Sah Sah Experimental.app';app.parent.mkdir()
  env=os.environ.copy();env['FILM_PLAYER_APP']=str(app);env['TMPDIR']=str(tmp)+'/'
  env['BOO_BUILD_ORIGINAL_RAYS']='1' if rays else '0'
  run('bash',ROOT/'platform/mac-film-player/build.sh',cwd=ROOT,env=env)
  resources=app/'Contents/Resources';legacy=resources/'asset-root.txt'
  if not legacy.is_file() or legacy.is_symlink():raise RuntimeError('Unexpected development app asset marker')
  legacy.unlink()
  recorded={}
  for name,source in assets:
   target=resources/'assets'/name;target.parent.mkdir(parents=True,exist_ok=True)
   shutil.copyfile(source,target)
   original=sha(source);copied=sha(target)
   if copied!=original:raise RuntimeError('Asset copy mismatch: '+name)
   recorded[name]={'bytes':target.stat().st_size,'sha256':copied}
  shaderRecord={}
  rayRecord={}
  resolveRecord={}
  for folder,payload,record in [('original-shaders',shaders,shaderRecord),('original-ray-shaders',rays,rayRecord),('original-resolve-shaders',resolve,resolveRecord)]:
   for name,source in payload:
    target=resources/folder/name;target.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(source,target)
    original=sha(source);copied=sha(target)
    if copied!=original:raise RuntimeError('Shader copy mismatch: '+name)
    record[name]={'bytes':target.stat().st_size,'sha256':copied}
  (resources/'asset-manifest.json').write_text(json.dumps({'scope':'experimental local player; not a release','assets':recorded,'optional_source_shaders':shaderRecord,'optional_ray_shaders':rayRecord,'optional_resolve_shaders':resolveRecord},indent=2)+'\n')
  run('codesign','--force','--sign','-','--timestamp=none',app)
  run('codesign','--verify','--deep','--strict',app)
  # Move before execution and use a clean environment and unrelated working
  # directory to exercise resolution relative to the app, not the checkout.
  relocated=stage/'relocated'/'Boo Sah Sah Experimental.app';relocated.parent.mkdir();os.rename(app,relocated)
  executable=relocated/'Contents/MacOS/FilmPlayer'
  libs=subprocess.check_output(['otool','-L',str(executable)],text=True)
  for line in libs.splitlines()[1:]:
   lib=line.strip().split(' (',1)[0]
   if not lib.startswith(('/usr/lib/','/System/Library/','@rpath/','@loader_path/','@executable_path/')):
    raise RuntimeError('Unexpected external dynamic library: '+lib)
  clean={'HOME':os.path.expanduser('~'),'PATH':'/usr/bin:/bin:/usr/sbin:/sbin'}
  run(executable,'--verify-bundle',cwd='/',env=clean)
  if shaders:
   sourceEnv=dict(clean,BOO_USE_BUNDLED_ORIGINAL='1',BOO_ORIGINAL_CITY='1',BOO_ORIGINAL_GLASS='1')
   run(executable,'--verify-bundle',cwd='/',env=sourceEnv)
  if rays:
   rayEnv=dict(sourceEnv,BOO_ALLOW_PARTIAL_RAY_SCENE='1',BOO_ORIGINAL_LIVE_SCENE='1',BOO_ORIGINAL_PRACTICAL_LIGHTS='0')
   run(executable,'--verify-bundled-rays',cwd='/',env=rayEnv)
   run(executable,'--verify-bundled-rays',cwd='/',env=dict(rayEnv,BOO_ORIGINAL_PRACTICAL_LIGHTS='1',BOO_ORIGINAL_PATH_LEVEL='3'))
  if resolve:
   run(executable,'--verify-bundled-rays',cwd='/',env=dict(rayEnv,BOO_USE_BUNDLED_RESOLVE='1',BOO_ORIGINAL_PATH_LEVEL='3'))
  run('codesign','--verify','--deep','--strict',relocated)
  if os.path.lexists(output):raise RuntimeError('Output path appeared during build; refusing to replace it')
  install_new(relocated,output)
  run('codesign','--verify','--deep','--strict',output)
 print('EXPERIMENTAL LOCAL PACKAGE:',output,flush=True)
 print('Offscreen smoke tests passed; full-film playback, visual parity and release readiness remain unverified.',flush=True)
if __name__=='__main__':
 try:main()
 except (OSError,RuntimeError,subprocess.CalledProcessError) as error:
  print('PACKAGE FAILED:',error,file=sys.stderr);sys.exit(1)
