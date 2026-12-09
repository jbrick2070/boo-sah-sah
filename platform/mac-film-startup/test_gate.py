import pathlib,subprocess,sys,tempfile,unittest
ROOT=pathlib.Path(__file__).resolve().parents[2];HERE=pathlib.Path(__file__).resolve().parent
class GateGenerator(unittest.TestCase):
 def test_adds_gate_to_copy_and_preserves_all_audit_callbacks(self):
  with tempfile.TemporaryDirectory() as d:
   base=pathlib.Path(d)/'base.swift';out=pathlib.Path(d)/'out.swift'
   subprocess.run([sys.executable,str(ROOT/'platform/mac-film-playback-audit/generate.py'),str(base)],cwd=ROOT,check=True,stdout=subprocess.DEVNULL)
   subprocess.run([sys.executable,str(HERE/'make_gate.py'),str(base),str(out)],cwd=ROOT,check=True,stdout=subprocess.DEVNULL)
   source=out.read_text()
   self.assertIn('PlaybackAudit.shared.presented(id:auditID,time:drawable.presentedTime)',source)
   self.assertIn('firstPresentationGate.observePresentedTime(presentedTime)',source)
   self.assertIn('firstPresentationGate.cancel()',source)
   self.assertIn('firstPresentationGate.deferSeek(frame)',source)
   self.assertIn('if !firstPresentationGateEnabled { try audio.start(); firstPresentationAudioStarted=true }',source)
   self.assertNotIn('if firstPresentationGateEnabled { try audio.start()',source)
 def test_rejects_drifted_input(self):
  with tempfile.TemporaryDirectory() as d:
   bad=pathlib.Path(d)/'bad.swift';out=pathlib.Path(d)/'out.swift';bad.write_text('unrelated')
   result=subprocess.run([sys.executable,str(HERE/'make_gate.py'),str(bad),str(out)],cwd=ROOT,capture_output=True)
   self.assertNotEqual(result.returncode,0);self.assertFalse(out.exists())
if __name__=='__main__':unittest.main()
