#!/usr/bin/env python3
"""Build an isolated instrumented player; run only with an explicit run command."""
import argparse,hashlib,json,os,pathlib,plistlib,shutil,subprocess,sys,tempfile,time
HERE=pathlib.Path(__file__).resolve().parent;ROOT=HERE.parent.parent

def sha(path):
 h=hashlib.sha256()
 with pathlib.Path(path).open('rb') as f:
  for chunk in iter(lambda:f.read(1024*1024),b''):h.update(chunk)
 return h.hexdigest()
def command(*args):return subprocess.check_output(args,cwd=ROOT,text=True).strip()
def status():return command('git','status','--porcelain','--untracked-files=all','--','assets','include','src','platform')
def sourcefiles(directory,names):
 if directory is None:return {}
 base=directory.expanduser().resolve();out={}
 for name in names:
  p=base/name
  if not p.is_file():raise RuntimeError('Missing shader file: '+str(p))
  out[name]=sha(p)
 return out

def main():
 p=argparse.ArgumentParser(description=__doc__);sub=p.add_subparsers(dest='command',required=True)
 b=sub.add_parser('build',help='compile only; never launches a player');b.add_argument('--allow-dirty',action='store_true',help='compile current in-progress source without a runnable report');b.add_argument('--with-rays',action='store_true',help='also compile the optional ray-enabled player variant')
 r=sub.add_parser('run',help='open only the separate audit player and save a new report directory')
 r.add_argument('mode',choices=['full','controls']);r.add_argument('output',type=pathlib.Path)
 r.add_argument('--audible',action='store_true',help='use this test player audio output instead of its muted default')
 r.add_argument('--first-presentation-gate',action='store_true',help='opt into holding startup until a positive presentation callback')
 r.add_argument('--source-dir',type=pathlib.Path,help='verified original raster shader directory')
 r.add_argument('--extended-glass',action='store_true',help='request additional source police, canopy and crystal glass');r.add_argument('--facades',action='store_true');r.add_argument('--lights',action='store_true');r.add_argument('--city-motion',action='store_true');r.add_argument('--director',action='store_true')
 r.add_argument('--ray-dir',type=pathlib.Path,help='verified partial ray shader directory; implies source live-scene director')
 r.add_argument('--path-level',type=int,choices=(1,2,3),help='request original diffuse path level; requires --ray-dir')
 a=p.parse_args();isrun=a.command=='run'
 if isrun and (a.extended_glass or a.facades or a.lights or a.city_motion or a.director or a.ray_dir or a.path_level) and not a.source_dir:raise RuntimeError('Source shaders are required for the requested source features')
 if isrun and a.path_level and not a.ray_dir:raise RuntimeError('Path mode requires a verified ray shader directory')
 source=sourcefiles(a.source_dir,['raster.metallib','metal-bindings.json']) if isrun else {}
 rays=sourcefiles(a.ray_dir,['PSRay.metallib','slots.json']) if isrun else {}
 revision=command('git','rev-parse','HEAD');dirty=status()
 if dirty and (isrun or not a.allow_dirty):raise RuntimeError('Player/asset inputs must be committed and clean before this operation:\n'+dirty)
 free=shutil.disk_usage(tempfile.gettempdir()).free
 if free<1024*1024*1024:raise RuntimeError('At least 1 GiB free temporary space is required for the isolated build')
 output=None
 if isrun:
  output=a.output.expanduser().absolute()
  if os.path.lexists(output):raise RuntimeError('Refusing to replace an existing output directory')
  output.mkdir(parents=False)
 try:
  with tempfile.TemporaryDirectory(prefix='boo-playback-audit-') as tmpname:
   tmp=pathlib.Path(tmpname);mainFile=tmp/'main.swift'
   subprocess.run([sys.executable,str(HERE/'generate.py'),str(mainFile)],cwd=ROOT,check=True)
   build=(ROOT/'platform/mac-film-player/build.sh').read_text()
   edits=[('cd "$(dirname "$0")/../.."','cd "$BOO_AUDIT_REPO"'),('platform/mac-film-player/main.swift ', '"$BOO_AUDIT_MAIN" '),
          ('cp platform/mac-film-player/Info.plist "$app/Contents/Info.plist"','cp "$BOO_AUDIT_INFO" "$app/Contents/Info.plist"')]
   for before,after in edits:
    if build.count(before)!=1:raise RuntimeError('Player build anchor changed: '+before)
    build=build.replace(before,after,1)
   buildFile=tmp/'build.sh';buildFile.write_text(build)
   info=plistlib.loads((ROOT/'platform/mac-film-player/Info.plist').read_bytes());info['CFBundleIdentifier']='org.boosahsah.mac-film-playback-audit';info['CFBundleName']='Boo Sah Sah Playback Audit'
   infoFile=tmp/'Info.plist';infoFile.write_bytes(plistlib.dumps(info))
   app=tmp/'Boo Sah Sah Playback Audit.app';env=os.environ.copy()
   for key in list(env):
    if key.startswith('BOO_'):del env[key]
   env.update(BOO_AUDIT_REPO=str(ROOT),BOO_AUDIT_MAIN=str(mainFile),BOO_AUDIT_INFO=str(infoFile),FILM_PLAYER_APP=str(app),TMPDIR=str(tmp)+'/')
   if (isrun and a.ray_dir) or (not isrun and a.with_rays):env['BOO_BUILD_ORIGINAL_RAYS']='1'
   logFile=(output/'build.log') if output else tmp/'build.log'
   with logFile.open('w') as log:
    code=subprocess.run(['bash',str(buildFile)],cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT).returncode
   if code:
    print(logFile.read_text(errors='replace')[-6000:],file=sys.stderr);raise RuntimeError('Isolated instrumented player build failed')
   binary=app/'Contents/MacOS/FilmPlayer';provenance={'revision':revision,'dirty_build':bool(dirty),'instrumented_main_sha256':sha(mainFile),'audit_source_sha256':sha(HERE/'Audit.swift'),'player_executable_sha256':sha(binary),'film_metallib_sha256':sha(app/'Contents/Resources/film.metallib'),'source_shaders':source,'ray_shaders':rays}
   if not isrun:
    print('PASS instrumented player compiled; no player was launched. Revision:',revision,'dirty:',bool(dirty));return
   if command('git','rev-parse','HEAD')!=revision or status():raise RuntimeError('Source changed during build; refusing to launch')
   # Source-level fade, end and paused-seek reference check runs offline before
   # the actual player, so it cannot interrupt the six-minute observation.
   with (output/'audio-offline.log').open('w') as log:
    audioCode=subprocess.run(['bash',str(ROOT/'platform/mac-film-audio/verify_coordinator.sh'),'--offline'],cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT).returncode
   if audioCode:raise RuntimeError('Offline audio reference check failed; no audit player was launched')
   if command('git','rev-parse','HEAD')!=revision or status():raise RuntimeError('Source changed during offline audio check; refusing to launch')
   provenance['offline_audio_reference']='PASS'
   # Keep the current graphical/login-session environment so AppKit and the
   # audio server can connect. Never copy it to the report; strip user renderer
   # overrides and dynamic-library injection so the selected profile is clear.
   runtime=os.environ.copy()
   for key in list(runtime):
    if key.startswith(('BOO_','DYLD_')):del runtime[key]
   runtime.update(BOO_PLAYBACK_AUDIT_MODE=a.mode,BOO_PLAYBACK_AUDIT_TRACE=str(output/'trace.json'),BOO_AUDIT_OFFLINE_AUDIO_PASSED='1')
   if a.first_presentation_gate:runtime['BOO_FIRST_PRESENT_GATE']='1'
   if source:runtime.update(BOO_ORIGINAL_OPAQUE_DIR=str(a.source_dir.expanduser().resolve()),BOO_ORIGINAL_CITY='1',BOO_ORIGINAL_GLASS='1')
   if a.extended_glass:runtime['BOO_ORIGINAL_GLASS_EXTENDED']='1'
   if a.facades:runtime['BOO_ORIGINAL_FACADES']='1'
   if a.lights:runtime['BOO_ORIGINAL_PRACTICAL_LIGHTS']='1'
   if a.city_motion:runtime['BOO_ORIGINAL_CITY_MOTION']='1'
   if a.director or a.ray_dir:runtime.update(BOO_ORIGINAL_LIVE_SCENE='1',BOO_AUDIT_DIRECTOR='1')
   if rays:runtime.update(BOO_ORIGINAL_RAY_DIR=str(a.ray_dir.expanduser().resolve()),BOO_ALLOW_PARTIAL_RAY_SCENE='1')
   if a.path_level:runtime['BOO_ORIGINAL_PATH_LEVEL']=str(a.path_level)
   provenance['mode']=a.mode;provenance['muted']=not a.audible;provenance['feature_flags']={k:v for k,v in runtime.items() if k.startswith('BOO_ORIGINAL_') or k in ('BOO_ALLOW_PARTIAL_RAY_SCENE','BOO_AUDIT_DIRECTOR','BOO_FIRST_PRESENT_GATE')}
   (output/'provenance.json').write_text(json.dumps(provenance,indent=2)+'\n')
   print('Starting only the isolated audit player; its window will close automatically.',flush=True)
   args=[str(binary)]+([] if a.audible else ['--muted']);deadline=time.monotonic()+(410 if a.mode=='full' else 65)
   with (output/'player.log').open('w') as log:
    child=subprocess.Popen(args,cwd='/',env=runtime,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
    try:
     while child.poll() is None and time.monotonic()<deadline:time.sleep(1)
     if child.poll() is None:child.terminate();raise RuntimeError('Audit player timed out; its own process was terminated')
     code=child.returncode
    finally:
     if child.poll() is None:
      child.terminate()
      try:child.wait(timeout=5)
      except subprocess.TimeoutExpired:child.kill();child.wait(timeout=5)
   if command('git','rev-parse','HEAD')!=revision or status():raise RuntimeError('Source changed during playback; trace is not eligible for a valid report')
   if isrun and (sourcefiles(a.source_dir,['raster.metallib','metal-bindings.json'])!=source or sourcefiles(a.ray_dir,['PSRay.metallib','slots.json'])!=rays):raise RuntimeError('Shader inputs changed during playback')
   analysis=subprocess.run([sys.executable,str(HERE/'analyze.py'),str(output/'trace.json'),str(output/'report.json')])
   if code!=0:raise RuntimeError('Audit player exited with status '+str(code))
   if analysis.returncode!=0:raise RuntimeError('Observed playback did not meet audit checks')
   print('Audit report:',output/'report.json')
 except BaseException as error:
  if output and output.is_dir():
   (output/'runner-failure.json').write_text(json.dumps({'result':'FAIL','reason':str(error)},indent=2)+'\n')
  raise
if __name__=='__main__':
 try:main()
 except (OSError,RuntimeError,subprocess.CalledProcessError) as error:print('PLAYBACK AUDIT FAILED:',error,file=sys.stderr);sys.exit(1)
