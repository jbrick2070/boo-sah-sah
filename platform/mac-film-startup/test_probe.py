import importlib.util, pathlib, subprocess, sys, unittest
from unittest.mock import patch
sys.dont_write_bytecode=True
path=pathlib.Path(__file__).with_name('probe.py');spec=importlib.util.spec_from_file_location('startup_probe',path)
probe=importlib.util.module_from_spec(spec);spec.loader.exec_module(probe)

class Child:
 def __init__(self,timeout=False,stubborn=False): self.pid=123;self.running=True;self.timeout=timeout;self.stubborn=stubborn;self.terminated=False;self.killed=False
 def poll(self): return None if self.running else 0
 def wait(self,timeout):
  if self.timeout and timeout==55: raise subprocess.TimeoutExpired('player',timeout)
  if self.stubborn and not self.killed: raise subprocess.TimeoutExpired('child',timeout)
  self.running=False;return 0
 def terminate(self): self.terminated=True
 def kill(self): self.killed=True

class ProbeSafety(unittest.TestCase):
 def test_normal_child_does_not_terminate_others(self):
  child,keeper=Child(),Child()
  with patch.object(probe.subprocess,'Popen',side_effect=[child,keeper]): self.assertEqual(probe.run_child('/tmp/test-app',{},None),0)
  self.assertFalse(child.terminated);self.assertFalse(keeper.terminated)
 def test_timeout_terminates_own_child(self):
  child,keeper=Child(timeout=True),Child()
  with patch.object(probe.subprocess,'Popen',side_effect=[child,keeper]): self.assertIsNone(probe.run_child('/tmp/test-app',{},None))
  self.assertTrue(child.terminated);self.assertFalse(child.running)
 def test_caffeinate_failure_cleans_child(self):
  child=Child()
  with patch.object(probe.subprocess,'Popen',side_effect=[child,OSError('unavailable')]):
   with self.assertRaises(OSError):probe.run_child('/tmp/test-app',{},None)
  self.assertTrue(child.terminated);self.assertFalse(child.running)
 def test_stubborn_child_is_killed(self):
  child,keeper=Child(timeout=True,stubborn=True),Child()
  with patch.object(probe.subprocess,'Popen',side_effect=[child,keeper]): self.assertIsNone(probe.run_child('/tmp/test-app',{},None))
  self.assertTrue(child.terminated and child.killed);self.assertFalse(child.running)
if __name__=='__main__':unittest.main()
