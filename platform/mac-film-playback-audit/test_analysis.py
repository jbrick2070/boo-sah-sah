#!/usr/bin/env python3
import importlib.util,pathlib,sys,unittest
sys.dont_write_bytecode=True
p=pathlib.Path(__file__).with_name('analyze.py');s=importlib.util.spec_from_file_location('audit_analyze',p);m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
def trace(mode='full'):
 n=21601 if mode=='full' else 5
 frames=[{'id':i,'callback':True,'presented_time':1000+i/60,'gpu_status':'completed','gpu_ms':5.0,'film_frame':min(i*800,m.DURATION),'clock_valid':True,'timeline':0,'width':1920,'height':1080} for i in range(n)]
 return {'mode':mode,'metadata':{'offline_audio_reference_passed':True,'muted':True},'frames':frames,'samples':[{'device_status':0,'device_id':1,'device_nominal_rate':48000,'timing_invalid':False,'visible':True,'latency_seconds':.005,'paused':False,'looping':False,'clock_available':True,'muted':True}],'events':[{'name':x,'ok':True} for x in m.REQUIRED_CONTROLS] if mode=='controls' else [],'finish':{'reason':'complete' if mode=='full' else 'controls_complete','underrun_frames':0,'decoder_failures':0}}
class Analysis(unittest.TestCase):
 def test_full_and_controls_pass(self):
  self.assertEqual(m.evaluate(trace())['result'],'PASS');self.assertEqual(m.evaluate(trace('controls'))['result'],'PASS')
 def test_real_failure_evidence_not_hidden(self):
  t=trace();t['frames'][5]['presented_time']=0;t['frames'][6]['callback']=False;t['frames'][7]['gpu_status']='error';t['finish']['underrun_frames']=1;t['samples'][0]['visible']=False
  f=m.evaluate(t)['failures'];self.assertTrue(any('zero presentation' in x for x in f));self.assertTrue(any('missing' in x for x in f));self.assertTrue(any('GPU' in x for x in f));self.assertTrue(any('underrun' in x for x in f));self.assertTrue(any('visible' in x for x in f))
 def test_cadence_resolution_and_controls_fail(self):
  t=trace();t['frames'][100]['width']=3000
  for f in t['frames']:f['presented_time']=1000+f['id']/50
  f=m.evaluate(t)['failures'];self.assertTrue(any('1440p' in x for x in f));self.assertTrue(any('cadence' in x for x in f))
  t=trace();[f.update(gpu_ms=20.0) for f in t['frames']];self.assertTrue(any('GPU frame time' in x for x in m.evaluate(t)['failures']))
  t=trace('controls');t['events']=[x for x in t['events'] if x['name']!='paused_seek'];self.assertTrue(any('paused_seek' in x for x in m.evaluate(t)['failures']))
 def test_audio_reference_and_route_drift_are_rejected(self):
  t=trace();t['metadata']['offline_audio_reference_passed']=False
  self.assertTrue(any('offline audio' in x for x in m.evaluate(t)['failures']))
  t=trace();changed=dict(t['samples'][0]);changed['device_nominal_rate']=44100;t['samples'].append(changed)
  self.assertTrue(any('sample rate changed' in x for x in m.evaluate(t)['failures']))
 def test_requested_technologies_need_observed_evidence(self):
  t=trace();t['metadata'].update({'source_requested':True,'ray_requested':True,'facades_requested':True,'lights_requested':True,'city_motion_requested':True,'director_requested':True})
  self.assertTrue(any('source opaque' in x for x in m.evaluate(t)['failures']))
  base=t['samples'][0];t['samples']=[]
  for time in (105,250,350):
   sample=dict(base,film_frame=time*48000,source_opaque='Encoded: practical lights active',source_city='Encoded: city',source_glass='Encoded: glass',source_facades='Encoded: facade',source_city_motion='Encoded: city motion',source_ray='GPU completed the command containing the original ray draw',director_enabled=True,director_failure='')
   t['samples'].append(sample)
  self.assertEqual(m.evaluate(t)['result'],'PASS')
  t['metadata']['extended_glass_requested']=True
  self.assertTrue(any('extended source glass' in x for x in m.evaluate(t)['failures']))
  for time in (86,250,350):t['samples'].append(dict(base,film_frame=time*48000,source_extended_glass='Encoded: glass',director_enabled=True,director_failure=''))
  self.assertEqual(m.evaluate(t)['result'],'PASS')
  for sample in t['samples']:sample['source_ray']='Ray fallback'
  self.assertTrue(any('ray draw' in x for x in m.evaluate(t)['failures']))
  for sample in t['samples']:sample['source_ray']='GPU completed the command containing the original ray draw';sample['source_path']='GPU completed High draw without marker'
  t['metadata']['path_level']=3;self.assertTrue(any('GPU marker' in x for x in m.evaluate(t)['failures']))
  for sample in t['samples']:sample['source_path']='GPU completed original High diffuse path shading; four-path marker confirmed'
  self.assertEqual(m.evaluate(t)['result'],'PASS')
 def test_early_end_and_stale_timeline_fail(self):
  t=trace();t['frames'][-1]['film_frame']=m.DURATION-1;self.assertTrue(any('one-shot end' in x for x in m.evaluate(t)['failures']))
  t=trace();t['frames'][500]['film_frame']=1;self.assertTrue(any('backwards' in x for x in m.evaluate(t)['failures']))
if __name__=='__main__':unittest.main()
