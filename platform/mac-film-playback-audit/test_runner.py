#!/usr/bin/env python3
"""Safety checks: failures must occur before an audit player is launched."""
import importlib.util,pathlib,sys,tempfile,unittest,unittest.mock
sys.dont_write_bytecode=True
p=pathlib.Path(__file__).with_name('run.py');spec=importlib.util.spec_from_file_location('audit_runner',p);runner=importlib.util.module_from_spec(spec);spec.loader.exec_module(runner)
class Guard(unittest.TestCase):
 def test_dirty_source_cannot_launch(self):
  with tempfile.TemporaryDirectory() as temp:
   target=pathlib.Path(temp)/'report'
   with unittest.mock.patch('sys.argv',['run.py','run','controls',str(target)]),unittest.mock.patch.object(runner,'command',return_value='revision'),unittest.mock.patch.object(runner,'status',return_value=' M platform/file'),unittest.mock.patch.object(runner.subprocess,'Popen') as launch:
    with self.assertRaisesRegex(RuntimeError,'committed and clean'):runner.main()
    launch.assert_not_called();self.assertFalse(target.exists())
 def test_gated_audit_still_refuses_dirty_source(self):
  with tempfile.TemporaryDirectory() as temp:
   target=pathlib.Path(temp)/'report'
   with unittest.mock.patch('sys.argv',['run.py','run','controls',str(target),'--first-presentation-gate']),unittest.mock.patch.object(runner,'command',return_value='revision'),unittest.mock.patch.object(runner,'status',return_value=' M platform/file'),unittest.mock.patch.object(runner.subprocess,'Popen') as launch:
    with self.assertRaisesRegex(RuntimeError,'committed and clean'):runner.main()
    launch.assert_not_called();self.assertFalse(target.exists())
 def test_existing_report_is_not_replaced(self):
  with tempfile.TemporaryDirectory() as temp:
   target=pathlib.Path(temp)/'report';target.mkdir();(target/'sentinel').write_text('keep')
   with unittest.mock.patch('sys.argv',['run.py','run','controls',str(target)]),unittest.mock.patch.object(runner,'command',return_value='revision'),unittest.mock.patch.object(runner,'status',return_value=''),unittest.mock.patch.object(runner.subprocess,'Popen') as launch:
    with self.assertRaisesRegex(RuntimeError,'existing output'):runner.main()
    launch.assert_not_called();self.assertEqual((target/'sentinel').read_text(),'keep')
 def test_path_without_ray_is_rejected(self):
  with tempfile.TemporaryDirectory() as temp:
   base=pathlib.Path(temp);(base/'raster.metallib').write_bytes(b'x');(base/'metal-bindings.json').write_text('{}');target=base/'report'
   with unittest.mock.patch('sys.argv',['run.py','run','controls',str(target),'--source-dir',temp,'--path-level','3']),unittest.mock.patch.object(runner.subprocess,'Popen') as launch:
    with self.assertRaisesRegex(RuntimeError,'requires a verified ray'):runner.main()
    launch.assert_not_called();self.assertFalse(target.exists())
 def test_extended_glass_without_library_is_rejected(self):
  with tempfile.TemporaryDirectory() as temp:
   target=pathlib.Path(temp)/'report'
   with unittest.mock.patch('sys.argv',['run.py','run','full',str(target),'--extended-glass']),unittest.mock.patch.object(runner.subprocess,'Popen') as launch:
    with self.assertRaisesRegex(RuntimeError,'Source shaders are required'):runner.main()
    launch.assert_not_called();self.assertFalse(target.exists())
 def test_source_feature_without_library_is_rejected(self):
  with tempfile.TemporaryDirectory() as temp:
   target=pathlib.Path(temp)/'report'
   with unittest.mock.patch('sys.argv',['run.py','run','controls',str(target),'--ray-dir',temp]),unittest.mock.patch.object(runner.subprocess,'Popen') as launch:
    with self.assertRaisesRegex(RuntimeError,'Source shaders are required'):runner.main()
    launch.assert_not_called();self.assertFalse(target.exists())
if __name__=='__main__':unittest.main()
