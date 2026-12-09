import os,pathlib,plistlib,subprocess,sys,tempfile,json,hashlib

def run_child(binary, env, log):
 child=subprocess.Popen([binary,'--muted'],cwd='/',env=env,stdout=log,stderr=subprocess.STDOUT)
 keeper=None
 try:
  keeper=subprocess.Popen(['caffeinate','-d','-w',str(child.pid)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  try:return child.wait(timeout=55)
  except subprocess.TimeoutExpired:return None
 finally:
  if child.poll() is None:
   child.terminate()
   try:child.wait(timeout=5)
   except subprocess.TimeoutExpired:child.kill();child.wait(timeout=5)
  if keeper is not None:
   try:keeper.wait(timeout=5)
   except subprocess.TimeoutExpired:keeper.terminate();keeper.wait(timeout=5)

def main():
 if sys.argv[1:] != ['--run']:
  print('Diagnostic opens its own temporary player window and uses the GPU. Run only with --run when other GPU measurements are idle.')
  sys.exit(0 if not sys.argv[1:] else 2)
 root=pathlib.Path(__file__).resolve().parents[2];audit=root/'platform/mac-film-playback-audit';out=pathlib.Path(tempfile.mkdtemp(prefix='boo-startup-evidence-',dir='/tmp')); print('EVIDENCE',out,flush=True)
 with tempfile.TemporaryDirectory(prefix='boo-startup-build-') as name:
  tmp=pathlib.Path(name); main=tmp/'main.swift';subprocess.run([sys.executable,str(audit/'generate.py'),str(main)],cwd=root,check=True)
  s=main.read_text(); changes=[('        view.delegate = self\n','        if ProcessInfo.processInfo.environment["BOO_STARTUP_MODE"] == "delay" { view.isPaused = true }\n        view.delegate = self\n'),('        if !firstPresentationGateEnabled { try audio.start(); firstPresentationAudioStarted=true }\n        window.makeKeyAndOrderFront(nil)','        let delayed = ProcessInfo.processInfo.environment["BOO_STARTUP_MODE"] == "delay"\n        if delayed { audio.isPaused = true }\n        if !firstPresentationGateEnabled { try audio.start(); firstPresentationAudioStarted=true }\n        window.makeKeyAndOrderFront(nil)'),('        NSApp.activate(ignoringOtherApps: true)\n        reportTimer','        NSApp.activate(ignoringOtherApps: true)\n        if delayed { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in guard let self=self else { return }; self.audio.isPaused=false; self.view.isPaused=false } }\n        reportTimer')]
  for a,b in changes:
   assert s.count(a)==1,(a,s.count(a));s=s.replace(a,b,1)
  main.write_text(s)
  build=(root/'platform/mac-film-player/build.sh').read_text(); ed=[('cd "$(dirname "$0")/../.."','cd "$BOO_AUDIT_REPO"'),('platform/mac-film-player/main.swift ','"$BOO_AUDIT_MAIN" '),('cp platform/mac-film-player/Info.plist "$app/Contents/Info.plist"','cp "$BOO_AUDIT_INFO" "$app/Contents/Info.plist"')]
  for a,b in ed: assert build.count(a)==1;build=build.replace(a,b,1)
  script=tmp/'build.sh';script.write_text(build);info=plistlib.loads((root/'platform/mac-film-player/Info.plist').read_bytes());info['CFBundleIdentifier']='org.boosahsah.mac-startup-diagnostic';info['CFBundleName']='Boo Startup Diagnostic';inf=tmp/'Info.plist';inf.write_bytes(plistlib.dumps(info));app=tmp/'Startup Diagnostic.app'
  env={k:v for k,v in os.environ.items() if not k.startswith(('BOO_','DYLD_'))};env.update(BOO_AUDIT_REPO=str(root),BOO_AUDIT_MAIN=str(main),BOO_AUDIT_INFO=str(inf),FILM_PLAYER_APP=str(app),TMPDIR=str(tmp)+'/')
  (out/'instrumented-main.sha256').write_text(hashlib.sha256(main.read_bytes()).hexdigest()+'\n');(out/'head.txt').write_text(subprocess.check_output(['git','rev-parse','HEAD'],cwd=root,text=True));(out/'status.txt').write_text(subprocess.check_output(['git','status','--porcelain','--untracked-files=all'],cwd=root,text=True))
  with (out/'build.log').open('w') as f: p=subprocess.run(['bash',str(script)],cwd=root,env=env,stdout=f,stderr=subprocess.STDOUT)
  if p.returncode: print('BUILD FAILED', (out/'build.log').read_text()[-4000:],flush=True);sys.exit(1)
  for label in ['baseline','delay','delay']:
   i=len(list(out.glob('trace-*.json')));trace=out/f'trace-{i}-{label}.json';log=out/f'player-{i}-{label}.log';e=env.copy();e.update(BOO_PLAYBACK_AUDIT_MODE='controls',BOO_PLAYBACK_AUDIT_TRACE=str(trace),BOO_AUDIT_OFFLINE_AUDIO_PASSED='0',BOO_STARTUP_MODE=label)
   print('RUN',i,label,flush=True)
   with log.open('w') as f:
    code=run_child(str(app/'Contents/MacOS/FilmPlayer'),e,f)
   if code is None: print('TIMEOUT',label,flush=True);continue
   if not trace.exists(): print('NO TRACE',label,code,log.read_text()[-1000:],flush=True);continue
   d=json.loads(trace.read_text());frames=d['frames'];z=[f['id'] for f in frames if f.get('callback') and f.get('presented_time')==0]; missing=[f['id'] for f in frames if not f.get('callback')];print('RESULT',label,'exit',code,'frames',len(frames),'zero',z,'missing',missing,'finish',d.get('finish',{}).get('reason'),'first',[(f.get('film_frame'),f.get('presented_time')) for f in frames[:4]],flush=True)

if __name__ == "__main__":
 main()
