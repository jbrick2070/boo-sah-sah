#!/usr/bin/env python3
"""Explicit, temporary first-presentation diagnostic; never a release audit."""
import hashlib,json,os,pathlib,plistlib,subprocess,sys,tempfile
sys.dont_write_bytecode=True
import probe

def screen_is_reported_locked():
 # This is a diagnostic signal from this Mac, not proof a drawable can present.
 try:
  root = subprocess.run(['/usr/sbin/ioreg', '-n', 'Root', '-d', '1'],
                        capture_output=True, text=True, timeout=4, check=True)
 except (OSError, subprocess.SubprocessError):
  return False
 return '"CGSSessionScreenIsLocked"=Yes' in root.stdout

def main():
 modes=['baseline','serial','ready','combined','animation','transaction','transaction-ready']
 args=sys.argv[1:]
 if not args or args[0]!='--run' or len(args)>2 or (len(args)==2 and args[1] not in modes+['compare-transactions']):
  print('Opens a separate muted diagnostic player and uses the GPU; pass --run [scenario|compare-transactions] only when other GPU tests are idle.')
  return 0 if not sys.argv[1:] else 2
 selected=([m for m in modes for _ in range(2)] if len(args)==1 else [args[1]])
 comparisons=['baseline','transaction','transaction-ready']
 if args[1:] == ['compare-transactions']:selected=comparisons*3
 if screen_is_reported_locked():
  print('BLOCKED: the Mac reports a locked screen; no diagnostic window was opened.', file=sys.stderr)
  return 3
 root=pathlib.Path(__file__).resolve().parents[2];here=pathlib.Path(__file__).resolve().parent
 out=pathlib.Path(tempfile.mkdtemp(prefix='boo-startup-order-',dir='/tmp'));print('EVIDENCE',out,flush=True)
 with tempfile.TemporaryDirectory(prefix='boo-first-present-build-') as name:
  tmp=pathlib.Path(name);base=tmp/'base.swift';mainfile=tmp/'main.swift'
  subprocess.run([sys.executable,str(root/'platform/mac-film-playback-audit/generate.py'),str(base)],cwd=root,check=True)
  subprocess.run([sys.executable,str(here/'make_gate.py'),str(base),str(mainfile)],cwd=root,check=True)
  subprocess.run([sys.executable,str(here/'make_order.py'),str(mainfile),str(base)],cwd=root,check=True)
  mainfile.write_bytes(base.read_bytes())
  build=(root/'platform/mac-film-player/build.sh').read_text()
  edits=[('cd "$(dirname "$0")/../.."','cd "$BOO_AUDIT_REPO"'),('platform/mac-film-player/main.swift ','"$BOO_AUDIT_MAIN" '),('cp platform/mac-film-player/Info.plist "$app/Contents/Info.plist"','cp "$BOO_AUDIT_INFO" "$app/Contents/Info.plist"')]
  for before,after in edits:
   if build.count(before)!=1:raise RuntimeError('build anchor changed: '+before)
   build=build.replace(before,after,1)
  buildfile=tmp/'build.sh';buildfile.write_text(build);info=plistlib.loads((root/'platform/mac-film-player/Info.plist').read_bytes())
  info['CFBundleIdentifier']='org.boosahsah.presentation-order-diagnostic';info['CFBundleName']='Boo First Presentation Diagnostic';infofile=tmp/'Info.plist';infofile.write_bytes(plistlib.dumps(info));app=tmp/'First Presentation Diagnostic.app'
  env={k:v for k,v in os.environ.items() if not k.startswith(('BOO_','DYLD_'))};env.update(BOO_AUDIT_REPO=str(root),BOO_AUDIT_MAIN=str(mainfile),BOO_AUDIT_INFO=str(infofile),FILM_PLAYER_APP=str(app),TMPDIR=str(tmp)+'/')
  (out/'head.txt').write_text(subprocess.check_output(['git','rev-parse','HEAD'],cwd=root,text=True));(out/'status.txt').write_text(subprocess.check_output(['git','status','--porcelain','--untracked-files=all'],cwd=root,text=True));(out/'main.sha256').write_text(hashlib.sha256(mainfile.read_bytes()).hexdigest()+'\n')
  with (out/'build.log').open('w') as log:result=subprocess.run(['bash',str(buildfile)],cwd=root,env=env,stdout=log,stderr=subprocess.STDOUT)
  if result.returncode:print((out/'build.log').read_text()[-6000:],file=sys.stderr);raise RuntimeError('isolated player build failed')
  passed=True
  for i,label in enumerate(selected):
   if screen_is_reported_locked():
    print('BLOCKED: the Mac reports a locked screen; stopped before the next window.', file=sys.stderr)
    return 3
   trace=out/f'trace-{i}-{label}.json';envrun=env.copy();envrun.update(BOO_PLAYBACK_AUDIT_MODE='controls',BOO_PLAYBACK_AUDIT_TRACE=str(trace),BOO_AUDIT_OFFLINE_AUDIO_PASSED='0',BOO_STARTUP_MODE='gate',BOO_ORDER_MODE=label,BOO_FIRST_PRESENT_GATE='1')
   print('RUN',i,label,flush=True)
   with (out/f'player-{i}-{label}.log').open('w') as log: code=probe.run_child(str(app/'Contents/MacOS/FilmPlayer'),envrun,log)
   if code!=0 or not trace.exists(): print('FAIL: child did not produce a trace',label,code,flush=True);passed=False;continue
   data=json.loads(trace.read_text());frames=data['frames'];events=data['events'];bad=[]
   waiting=[f for f in frames if f.get('gate_state')=='waiting']
   if any(f['film_frame']!=0 or f['render_frame']!=0 or f['source_frame']!=0 or f['track_frame']!=0 or f['audio_started'] for f in waiting):bad.append('opening frame or audio advanced before gate release')
   if any(not f.get('callback') or f.get('gpu_status')!='completed' for f in frames):bad.append('missing drawable callback or GPU completion')
   zeros=[f['id'] for f in frames if f.get('callback') and f.get('presented_time')==0]
   first=[e for e in events if e['name']=='gate_first_presented'];closed=[e for e in events if e['name']=='gate_window_closed']
   if label=='gate-cancel':
    if first or len(closed)!=1 or closed[0]['state']!='cancelled' or closed[0]['audio_started'] or data['finish']['reason']!='failed':bad.append('cancel did not stop startup before first presentation')
   else:
    if len(first)!=1 or first[0]['presented_time']<=0 or first[0]['frame']!=0 or first[0]['film_frame']!=0 or first[0]['track_frame']!=0 or first[0]['audio_started']:bad.append('first-presented release not at silent opening frame')
    if label=='gate-pause-cancel':
     if len(closed)!=1 or closed[0]['state']!='cancelled' or closed[0]['audio_started'] or data['finish']['reason']!='failed':bad.append('closing after paused release started audio or failed to cancel')
    elif data['finish']['reason']!='controls_complete':bad.append('control scenario incomplete')
    if label in ('gate-pause','gate-pause-seek','gate-pause-cancel'):
     hold=[e for e in events if e['name']=='gate_pause_hold'];resume=[e for e in events if e['name']=='gate_resume']
     expected_clock=150*48000 if label=='gate-pause-seek' else 0
     expected_resumes=0 if label=='gate-pause-cancel' else 1
     if len(hold)!=1 or hold[0]['desired_play'] or hold[0]['audio_started'] or hold[0]['film_frame'] or hold[0]['track_frame'] or hold[0]['clock_frame']!=expected_clock or len(resume)!=expected_resumes:bad.append('pre-start pause intent failed')
    if label in ('gate-seek','gate-pause-seek'):
     pending=[e for e in events if e['name']=='gate_deferred_seek']
     if len(pending)!=1 or pending[0]['frame']!=150*48000 or not any(f.get('film_frame',0)>=150*48000 for f in frames):bad.append('pre-start seek was not deferred and applied')
   if label in ('ready','combined','transaction-ready') and len([e for e in events if e['name']=='order_ready'])!=1:bad.append('visible display readiness not observed')
   if not frames:bad.append('no drawables')
   print('RESULT',label,'frames',len(frames),'waiting',len(waiting),
         'zero_timestamp_count',len(zeros),'first_zero_timestamp_ids',zeros[:8],
         'reason',data['finish']['reason'],'problems',bad,flush=True)
   (out/f'assessment-{i}.json').write_text(json.dumps({'scenario':label,'strict_zero_timestamp_failure':bool(zeros),'frames':len(frames),'zero_timestamp_ids':zeros,'problems':bad,'strict_audit':'NOT RUN; zero callbacks remain failures'},indent=2)+'\n')
   if bad:passed=False
  print('PROTOCOL', 'VALID' if passed else 'INVALID','all zero timestamps retained; strict release audit NOT RUN',flush=True)
  return 0 if passed else 1
if __name__=='__main__':sys.exit(main())
