#!/usr/bin/env python3
"""Check packaging refuses overwrite and low-space builds before invoking Xcode."""
import importlib.util,pathlib,sys,tempfile,types,unittest,unittest.mock
sys.dont_write_bytecode=True
module=pathlib.Path(__file__).with_name('package.py')
spec=importlib.util.spec_from_file_location('boo_package',module);package=importlib.util.module_from_spec(spec);spec.loader.exec_module(package)
class Preflight(unittest.TestCase):
 def test_existing_output_is_preserved(self):
  with tempfile.TemporaryDirectory() as directory:
   target=pathlib.Path(directory)/'Existing.app';target.mkdir();sentinel=target/'keep';sentinel.write_text('untouched')
   with unittest.mock.patch('sys.argv',['package.py',str(target)]),unittest.mock.patch.object(package,'run') as build:
    with self.assertRaisesRegex(SystemExit,'Refusing to replace'):package.main()
    build.assert_not_called();self.assertEqual(sentinel.read_text(),'untouched')
 def test_atomic_destination_reservation(self):
  with tempfile.TemporaryDirectory() as directory:
   base=pathlib.Path(directory);staged=base/'stage.app';(staged/'Contents').mkdir(parents=True)
   (staged/'Contents'/'marker').write_text('source')
   target=base/'Existing.app';target.mkdir();(target/'marker').write_text('keep')
   with self.assertRaises(FileExistsError):package.install_new(staged,target)
   self.assertEqual((target/'marker').read_text(),'keep');self.assertTrue((staged/'Contents'/'marker').exists())
   fresh=base/'Fresh.app';package.install_new(staged,fresh)
   self.assertEqual((fresh/'Contents'/'marker').read_text(),'source')
 def test_missing_optional_shader_stops_before_build(self):
  with tempfile.TemporaryDirectory() as directory:
   target=pathlib.Path(directory)/'New.app'; missing=pathlib.Path(directory)/'missing-shaders'
   with unittest.mock.patch('sys.argv',['package.py',str(target),'--source-shaders',str(missing)]),unittest.mock.patch.object(package,'run') as build:
    with self.assertRaisesRegex(SystemExit,'Missing source shader'):package.main()
    build.assert_not_called();self.assertFalse(target.exists())
 def test_ray_requires_raster_and_reflection(self):
  import json
  with tempfile.TemporaryDirectory() as directory:
   base=pathlib.Path(directory);target=base/'New.app';ray=base/'ray';ray.mkdir()
   with unittest.mock.patch('sys.argv',['package.py',str(target),'--ray-shaders',str(ray)]),unittest.mock.patch.object(package,'run') as build:
    with self.assertRaisesRegex(SystemExit,'requires --source-shaders'):package.main()
    build.assert_not_called()
   with self.assertRaisesRegex(ValueError,'Missing'):package.ray_payload.validate(ray)
   (ray/'PSRay.metallib').write_bytes(b'MTLBfake');(ray/'slots.json').write_text(json.dumps({'PSRay':{'scene':['buffer',6]}}))
   with self.assertRaisesRegex(ValueError,'ABI'):package.ray_payload.validate(ray)
   (ray/'PSRay.metallib').write_bytes(b'bad!')
   with self.assertRaisesRegex(ValueError,'header'):package.ray_payload.validate(ray)
 def test_resolve_requires_rays_before_build(self):
  with tempfile.TemporaryDirectory() as dir:
   root=pathlib.Path(dir)
   with unittest.mock.patch('sys.argv',['package.py',str(root/'New.app'),'--resolve-shaders',str(root)]),unittest.mock.patch.object(package,'run') as build:
    with self.assertRaisesRegex(SystemExit,'requires --ray-shaders'):package.main()
    build.assert_not_called()
 def test_resolve_resource_validation(self):
  import hashlib,json
  with tempfile.TemporaryDirectory() as dir:
   d=pathlib.Path(dir)
   with self.assertRaisesRegex(ValueError,'Missing'):package.resolve_payload.validate(d)
   src=package.ROOT/'assets/shaders'
   inputs=[package.HERE.parent/'mac-film-history/stages.json']+[p for p in src.iterdir() if p.suffix in {'.h','.hlsli','.hlsl'}]
   lib=d/'history.metallib';bindings=d/'bindings.json';manifest=d/'translation.json'
   lib.write_bytes(b'MTLBfixture')
   reflection={'VSAccum':{},'PSAccumBlend':{'accumSrc':['texture',0]},'PSAccumResolve':{'accumSrc':['texture',0]},'PSDeterministicResolve':{'DenoiseResolveCB':['buffer',0],'gResNormRough':['texture',0],'gResDiffRadHit':['texture',1],'gResSpecRadHit':['texture',2],'gResModViewZ':['texture',3]}}
   bindings.write_text(json.dumps(reflection))
   meta={'inputs':{p.name:package.sha(p) for p in inputs},'metallib':package.sha(lib),'bindings':package.sha(bindings)}
   manifest.write_text(json.dumps(meta))
   self.assertEqual(len(package.resolve_payload.validate(d)),3)
   lib.write_bytes(b'MTLBcorrupt')
   with self.assertRaisesRegex(ValueError,'digest mismatch'):package.resolve_payload.validate(d)
   lib.write_bytes(b'MTLBfixture')
   reflection['PSDeterministicResolve']['gResNormRough']=['texture',1];bindings.write_text(json.dumps(reflection))
   meta['bindings']=package.sha(bindings);manifest.write_text(json.dumps(meta))
   with self.assertRaisesRegex(ValueError,'reflection ABI'):package.resolve_payload.validate(d)
   manifest.rename(d/'saved.json');manifest.symlink_to(d/'saved.json')
   with self.assertRaisesRegex(ValueError,'linked'):package.resolve_payload.validate(d)
 def test_low_space_stops_before_build(self):
  with tempfile.TemporaryDirectory() as directory:
   target=pathlib.Path(directory)/'New.app'
   with unittest.mock.patch('sys.argv',['package.py',str(target)]),unittest.mock.patch.object(package.os,'statvfs',return_value=types.SimpleNamespace(f_bavail=1,f_frsize=4096)),unittest.mock.patch.object(package,'run') as build:
    with self.assertRaisesRegex(SystemExit,'Insufficient free space'):package.main()
    build.assert_not_called();self.assertFalse(target.exists())
if __name__=='__main__':unittest.main()
