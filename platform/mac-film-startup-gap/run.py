#!/usr/bin/env python3
"""Explicit isolated 82-second transition experiment; never a release audit."""
import hashlib,json,os,pathlib,subprocess,sys,tempfile
sys.dont_write_bytecode=True
HERE=pathlib.Path(__file__).resolve().parent;ROOT=HERE.parents[1]
sys.path.insert(0,str(ROOT/'platform/mac-film-startup'))
import probe
if sys.argv[1:]!=['--run']:
 print('Opens temporary muted diagnostic windows and uses the GPU. Pass --run only with a free GPU.')
 sys.exit(0 if not sys.argv[1:] else 2)
raster=pathlib.Path(os.environ.get('BOO_GAP_RASTER','/var/folders/v6/x68z01mx0j9fjkxsxl98zt3c0000gn/T/boo-m2-batch.jft19f/build')).resolve()
for n in ('raster.metallib','metal-bindings.json'):
 if not (raster/n).is_file():raise SystemExit('Missing source shader: '+str(raster/n))
out=pathlib.Path(tempfile.mkdtemp(prefix='boo-transition-gap-',dir='/tmp'));print('EVIDENCE',out,flush=True)
with tempfile.TemporaryDirectory(prefix='boo-transition-gap-build-') as temp:
 tmp=pathlib.Path(temp);work=tmp/'work';subprocess.run([sys.executable,str(HERE/'prepare.py'),str(work)],check=True);checkout=work/'checkout';app=tmp/'Gap Diagnostic.app'
 clean={k:v for k,v in os.environ.items() if not k.startswith(('BOO_','DYLD_'))};build=clean.copy();build.update(FILM_PLAYER_APP=str(app),TMPDIR=str(tmp)+'/')
 provenance={'head':subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip(),'status':subprocess.check_output(['git','status','--porcelain','--untracked-files=all'],cwd=ROOT,text=True).splitlines(),'source':{n:hashlib.sha256((raster/n).read_bytes()).hexdigest() for n in ('raster.metallib','metal-bindings.json')}}
 (out/'provenance.json').write_text(json.dumps(provenance,indent=2)+'\n')
 print('BUILD temporary instrumented player',flush=True)
 with (out/'build.log').open('w') as f:code=subprocess.run(['bash','platform/mac-film-player/build.sh'],cwd=checkout,env=build,stdout=f,stderr=subprocess.STDOUT).returncode
 if code:print((out/'build.log').read_text()[-5000:],file=sys.stderr);sys.exit(1)
 flags=dict(BOO_FIRST_PRESENT_GATE='1',BOO_ORIGINAL_OPAQUE_DIR=str(raster),BOO_ORIGINAL_CITY='1',BOO_ORIGINAL_GLASS='1',BOO_ORIGINAL_GLASS_EXTENDED='1',BOO_ORIGINAL_FACADES='1',BOO_ORIGINAL_PRACTICAL_LIGHTS='1',BOO_ORIGINAL_CITY_MOTION='1',BOO_ORIGINAL_LIVE_SCENE='1')
 ok=True
 for i,mode in enumerate(('async','sync','prewarm')):
  env=clean.copy();env.update(flags);env['BOO_GAP_PREWARM']='1' if mode=='prewarm' else '0';env['BOO_GAP_ASYNC']='1' if mode=='async' else '0'
  log=out/f'{i}-{mode}.log';print('RUN',mode,i,flush=True)
  with log.open('w') as f:code=probe.run_child(str(app/'Contents/MacOS/FilmPlayer'),env,f)
  s=log.read_text(errors='replace');lines=[line for line in s.splitlines() if line.startswith('BSSGAP')];(out/f'{i}-{mode}-stages.txt').write_text('\n'.join(lines)+'\n')
  compile_marker='stage=async_glass_pso result=ok' if mode=='async' else 'stage=glass_pso'
  required=(compile_marker,'stage=police_mesh','stage=police_buffers','stage=glass_bounds','stage=frame_encode','stage=frame_present')
  missing=[part for part in required if part not in s]
  if mode=='async' and ('stage=glass_pso' in s or 'glass=Encoded' not in s):missing.append('source glass drawn without synchronous compilation')
  if mode=='prewarm' and 'stage=worker_prewarm result=ok' not in s:missing.append('successful worker prewarm')
  print('RESULT',mode,'exit',code,'missing',missing,flush=True)
  for line in lines:
   if any(k in line for k in ('stage=glass_pso','stage=async_glass','stage=police_mesh','stage=police_buffers','stage=worker_prewarm')):print(line,flush=True)
  ok &= code==0 and not missing
 print('DIAGNOSTIC', 'COMPLETED' if ok else 'INCOMPLETE', 'not a playback audit or performance qualification',flush=True)
 sys.exit(0 if ok else 1)
