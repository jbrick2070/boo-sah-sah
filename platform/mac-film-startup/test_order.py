#!/usr/bin/env python3
"""CPU-only checks that order experiments stay in the temporary player."""
import pathlib, subprocess, sys, tempfile, unittest
sys.dont_write_bytecode=True
HERE=pathlib.Path(__file__).resolve().parent
ROOT=HERE.parents[1]

class OrderGeneration(unittest.TestCase):
 def test_generation_and_changed_anchor_rejected(self):
  with tempfile.TemporaryDirectory() as d:
   base=pathlib.Path(d)/'base.swift';gate=pathlib.Path(d)/'gate.swift';order=pathlib.Path(d)/'order.swift'
   for args in ([ROOT/'platform/mac-film-playback-audit/generate.py',base],[HERE/'make_gate.py',base,gate],[HERE/'make_order.py',gate,order]):
    subprocess.run([sys.executable,*map(str,args)],cwd=ROOT,check=True,stdout=subprocess.DEVNULL)
   s=order.read_text()
   self.assertIn('window.displayLink(target:self',s)
   self.assertIn('orderInFlight = true',s)
   self.assertIn('view.presentsWithTransaction = orderUsesTransaction',s)
   self.assertIn('command.commit()\n                command.waitUntilScheduled()\n                drawable.present()',s)
   self.assertIn('self.view.presentsWithTransaction = false',s)
   self.assertIn('firstPresentationGate.observePresentedTime(presentedTime)',s)
   self.assertIn('PlaybackAudit.shared.presented(',s)
   gate.write_text(gate.read_text().replace('view.delegate = self','view.delegate = nil'))
   r=subprocess.run([sys.executable,str(HERE/'make_order.py'),str(gate),str(order)],capture_output=True,text=True)
   self.assertNotEqual(r.returncode,0)
   self.assertIn('order instrumentation anchor changed',r.stderr)

if __name__=='__main__': unittest.main()
