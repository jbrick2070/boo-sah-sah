#!/usr/bin/env python3
"""Evaluate observed player events; this does not certify contention or A/V sync."""
import argparse,json,math,pathlib,statistics,sys
DURATION=360*48000
REQUIRED_CONTROLS=('startup','pause','paused_seek','resume','ending','replay','loop')

def percentile(values,q):
 if not values:return None
 values=sorted(values);return values[math.ceil(q*len(values))-1]

def evaluate(trace):
 mode=trace.get('mode');frames=trace.get('frames',[]);events=trace.get('events',[]);samples=trace.get('samples',[]);finish=trace.get('finish',{})
 failures=[];measure={}; require=lambda good,message: failures.append(message) if not good else None
 require(mode in ('full','controls'),'unknown audit mode')
 require(trace.get('metadata',{}).get('offline_audio_reference_passed') is True,'offline audio reference check was not recorded as passing')
 require(finish.get('reason')==('complete' if mode=='full' else 'controls_complete'),'run did not complete its requested scenario')
 require(not finish.get('draw_error'),'player reported a rendering error')
 require(not finish.get('overflow',False),'audit frame buffer overflowed')
 require(finish.get('underrun_frames')==0,'audio source reported underrun frames')
 require(finish.get('decoder_failures')==0,'audio decoder reported failures')
 require(bool(samples),'no audio/visibility samples')
 if samples:
  require(all(s.get('device_status')==0 and s.get('device_id',0)>0 for s in samples),'default output device was unavailable')
  require(len({s.get('device_id') for s in samples})==1,'default output device changed during run')
  require(len({s.get('device_nominal_rate') for s in samples})==1,'output device nominal sample rate changed during run')
  require(all(isinstance(s.get('device_nominal_rate'),(int,float)) and s['device_nominal_rate']>0 for s in samples),'output device nominal sample rate unavailable')
  require(all(not s.get('timing_invalid',True) for s in samples),'audio presentation timing was invalid')
  require(all(s.get('visible',False) for s in samples),'test window was not reported visible throughout')
  if mode=='full':
   require(all(not s.get('paused',True) for s in samples),'film was paused during the uninterrupted run')
   require(all(not s.get('looping',True) for s in samples),'film looping was enabled during the one-shot run')
   require(sum(bool(s.get('clock_available')) for s in samples)/len(samples)>=.99,'audio presentation estimate was unavailable for over 1% of sampled time')
  require(all(isinstance(s.get('latency_seconds'),(int,float)) and math.isfinite(s['latency_seconds']) and 0<=s['latency_seconds']<10 for s in samples),'audio presentation latency unavailable or invalid')
  validLatency=[s['latency_seconds'] for s in samples if isinstance(s.get('latency_seconds'),(int,float)) and math.isfinite(s['latency_seconds']) and 0<=s['latency_seconds']<10]
  measure['audio_device_ids']=sorted({s.get('device_id') for s in samples if isinstance(s.get('device_id'),int)})
  measure['audio_nominal_rates']=sorted({s.get('device_nominal_rate') for s in samples if isinstance(s.get('device_nominal_rate'),(int,float)) and math.isfinite(s['device_nominal_rate'])})
  measure['reported_output_latency_seconds']={'min':min(validLatency),'max':max(validLatency)} if validLatency else None
  lead=[(s['source_frame']-s['film_frame'])/48 for s in samples if s.get('clock_available') and isinstance(s.get('source_frame'),int) and isinstance(s.get('film_frame'),int) and abs(s['source_frame']-s['film_frame'])<48000]
  measure['source_minus_estimated_film_ms']={'min':min(lead),'max':max(lead)} if lead else None
  meta=trace.get('metadata',{})
  if 'muted' in meta:require(all(s.get('muted')==meta['muted'] for s in samples),'test player mute setting changed during run')
  if meta.get('director_requested'):
   require(all(s.get('director_enabled') and not s.get('director_failure') for s in samples),'requested director did not remain enabled')
  keys=('source_opaque','source_city','source_glass','source_extended_glass','source_facades','source_city_motion','source_tensor','source_ray','source_path','codec','particles')
  measure['technology_statuses']={k:sorted({str(s[k]) for s in samples if k in s})[:20] for k in keys}
  if mode=='full' and meta.get('source_requested'):
   def at(time,key):return any(abs(s.get('film_frame',0)/48000-time)<=2 and str(s.get(key,'')).startswith('Encoded') for s in samples)
   for time in (105,250,350):
    require(at(time,'source_opaque'),f'requested source opaque pass not observed at {time}s')
    require(at(time,'source_city'),f'requested source city pass not observed at {time}s')
   for time in (105,350):require(at(time,'source_glass'),f'requested source glass pass not observed at {time}s')
   if meta.get('extended_glass_requested'):
    for time in (86,250,350):require(at(time,'source_extended_glass'),f'requested extended source glass pass not observed at {time}s')
  if mode=='full' and meta.get('facades_requested'):require(any(str(s.get('source_facades','')).startswith('Encoded') for s in samples),'requested source facade pass was not observed')
  if mode=='full' and meta.get('city_motion_requested'):require(any(str(s.get('source_city_motion','')).startswith('Encoded') for s in samples),'requested source city-motion pass was not observed')
  if mode=='full' and meta.get('lights_requested'):require(any('practical lights active' in str(s.get('source_opaque','')) for s in samples),'requested practical lights were not observed')
  if mode=='full' and meta.get('ray_requested'):require(any('GPU completed the command containing the original ray draw' in str(s.get('source_ray','')) for s in samples),'requested source ray draw did not report a GPU-completed command')
  pathLevel=meta.get('path_level',0)
  if mode=='full' and pathLevel:
   if pathLevel==3:require(any('four-path marker confirmed' in str(s.get('source_path','')) for s in samples),'requested High path draw did not confirm its GPU marker')
   else:require(any(f'GPU completed the original draw with path level {pathLevel}' in str(s.get('source_path','')) for s in samples),'requested path-level command did not report GPU completion')
 ids=[f.get('id') for f in frames];require(all(isinstance(i,int) and i>=0 for i in ids) and len(ids)==len(set(ids)),'invalid or duplicate submitted frame identifiers')
 valid=[f for f in frames if f.get('callback') and isinstance(f.get('presented_time'),(int,float)) and math.isfinite(f['presented_time']) and f['presented_time']>0]
 zero=sum(bool(f.get('callback')) and f.get('presented_time',0)==0 for f in frames)
 invalid=sum(bool(f.get('callback')) and (not isinstance(f.get('presented_time'),(int,float)) or not math.isfinite(f.get('presented_time',float('nan'))) or f.get('presented_time',0)<0) for f in frames)
 missing=sum(not f.get('callback',False) for f in frames)
 failed=sum(f.get('gpu_status') not in ('completed',) for f in frames)
 measure.update(submitted=len(frames),presented=len(valid),zero_timestamp_callbacks=zero,invalid_timestamp_callbacks=invalid,missing_callbacks=missing,missing_or_failed_gpu=failed)
 require(len(valid)>=3,'fewer than three actual presented timestamps')
 require(zero==0,'drawable callback reported a zero presentation timestamp')
 require(invalid==0,'drawable callback reported an invalid presentation timestamp')
 require(missing==0,'drawable presentation callbacks remained missing after drain')
 require(failed==0,'GPU completion was missing or failed after drain')
 if frames:
  require(all(f.get('width',0)>0 and f.get('height',0)>0 and f.get('width',0)<=2560 and f.get('height',0)<=1440 for f in frames),'rendered drawable exceeded the 1440p ceiling or had invalid dimensions')
  measure['drawable_sizes']=sorted({f"{f.get('width')}x{f.get('height')}" for f in frames})
  gpu=[f.get('gpu_ms') for f in frames if isinstance(f.get('gpu_ms'),(int,float)) and math.isfinite(f['gpu_ms']) and f['gpu_ms']>0]
  measure['gpu_timed_frames']=len(gpu);measure['gpu_p95_ms']=percentile(gpu,.95)
  require(len(gpu)==len(frames),'GPU timing unavailable for one or more submitted frames')
  if mode=='full':require(bool(gpu) and percentile(gpu,.95)<=16.67,'p95 GPU frame time exceeded 16.67 ms')
 if mode=='controls':
  byname={e.get('name'):e for e in events}
  for name in REQUIRED_CONTROLS:require(name in byname and byname[name].get('ok') is True,'control step failed or missing: '+name)
 if mode=='full' and valid:
  ordered=sorted(valid,key=lambda f:f['presented_time'])
  require(all(ordered[i]['presented_time']>ordered[i-1]['presented_time'] for i in range(1,len(ordered))),'duplicate or non-increasing presentation timestamps')
  valid_clock=[f for f in ordered if f.get('clock_valid')]
  require(len(valid_clock)/len(ordered)>=.99,'presentation clock was unavailable for over 1% of presented frames')
  if valid_clock:
   require(valid_clock[0].get('film_frame',DURATION)<=24000,'first measured film frame was later than 0.5 seconds')
   require(all(valid_clock[i].get('film_frame',0)>=valid_clock[i-1].get('film_frame',0) for i in range(1,len(valid_clock))),'film timeline moved backwards during uninterrupted run')
   require(len({f.get('timeline') for f in valid_clock})==1,'timeline changed during the uninterrupted run')
   require(max(f.get('film_frame',0) for f in valid_clock)>=DURATION,'presented film did not reach its one-shot end')
   # Limit measured cadence to the interval through the first presented end frame.
   first_end=next((i for i,f in enumerate(valid_clock) if f.get('film_frame',0)>=DURATION),None)
   if first_end is not None:
    segment=valid_clock[:first_end+1];times=[f['presented_time'] for f in segment];intervals=[(b-a)*1000 for a,b in zip(times,times[1:])]
    duration=times[-1]-times[0] if len(times)>1 else 0;fps=(len(times)-1)/duration if duration>0 else 0
    measure.update(measured_seconds=duration,observed_fps=fps,p95_interval_ms=percentile(intervals,.95),p99_interval_ms=percentile(intervals,.99),maximum_interval_ms=max(intervals,default=None),intervals_over_33_4ms=sum(v>33.4 for v in intervals))
    require(350<=duration<=370,'uninterrupted presented duration was outside 350–370 seconds')
    require(fps>=59,'observed presented cadence was below 59 fps')
    require(bool(intervals) and percentile(intervals,.95)<=20,'p95 presentation interval exceeded 20 ms')
    require(bool(intervals) and percentile(intervals,.99)<=33.4,'p99 presentation interval exceeded 33.4 ms')
    require(bool(intervals) and max(intervals)<=100,'a presentation gap exceeded 100 ms')
  else:failures.append('no valid presented audio timeline')
 return {'result':'PASS' if not failures else 'FAIL','performance_qualification':'UNVERIFIED','acoustic_av_sync':'UNVERIFIED','visual_parity':'UNVERIFIED','mode':mode,'failures':failures,'measurements':measure,
         'limitations':['Observed execution only; uncontended conditions are not established and source is checked only at checkpoints.','Audio timing is a software estimate; audibility, live fade level and acoustic A/V synchronization are not established.','Presentation callbacks do not prove visual fidelity or that an observer saw the window.']}

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('trace',type=pathlib.Path);p.add_argument('report',type=pathlib.Path);a=p.parse_args()
 try:
  trace=json.loads(a.trace.read_text());report=evaluate(trace);a.report.write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report,indent=2));return 0 if report['result']=='PASS' else 1
 except (OSError,ValueError,TypeError,KeyError) as e:print('AUDIT ANALYSIS FAILED:',e,file=sys.stderr);return 1
if __name__=='__main__':sys.exit(main())
