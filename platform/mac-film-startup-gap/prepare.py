#!/usr/bin/env python3
"""Create a fail-closed, disposable instrumented checkout; no app is launched."""
from pathlib import Path
import sys
if len(sys.argv)!=2:raise SystemExit('usage: prepare.py NEW_SCRATCH_DIRECTORY')
root=Path(__file__).resolve().parents[2];work=Path(sys.argv[1]).resolve();work.mkdir();out=work/'checkout';out.mkdir();patches={}
def read(p):return patches.get(p,(root/p).read_text())
def replace(p,a,b):
 s=read(p)
 if s.count(a)!=1:raise SystemExit(f'changed anchor {p}: {a!r} count={s.count(a)}')
 patches[p]=s.replace(a,b,1)
m='platform/mac-film-original-graph/OriginalOpaqueRenderer.mm'
replace(m,'#include "../mac-film-mesh/ShanghaiScene.hpp"','#include "../mac-film-mesh/ShanghaiScene.hpp"\n#include <chrono>\n#include <cstdio>\nstatic double gapNow() {return std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now().time_since_epoch()).count();}')
replace(m,'        _glassPipeline = [_device newRenderPipelineStateWithDescriptor:descriptor error:error];',
        '        double gapPipeline=gapNow();\n        _glassPipeline = [_device newRenderPipelineStateWithDescriptor:descriptor error:error];\n'
        '        fprintf(stderr,"BSSGAP stage=glass_pso ms=%.3f\\n",gapNow()-gapPipeline);')
replace(m,'    [_device newRenderPipelineStateWithDescriptor:descriptor',
        '    const double gapAsyncStart=gapNow();\n    [_device newRenderPipelineStateWithDescriptor:descriptor')
replace(m,'                self->_prewarmedGlassPipeline = pipeline;',
        '                self->_prewarmedGlassPipeline = pipeline;\n'
        '                fprintf(stderr,"BSSGAP stage=async_glass_pso result=%s ms=%.3f\\n",pipeline?"ok":"error",gapNow()-gapAsyncStart);')
m='platform/mac-film-original-glass/ExtendedRenderer.inc'
replace(m,'                auto m=boo::buildShanghaiPoliceHelicopter();', '                double gapMesh=gapNow(); auto m=boo::buildShanghaiPoliceHelicopter(); fprintf(stderr,"BSSGAP stage=police_mesh ms=%.3f\\n",gapNow()-gapMesh);')
replace(m,'                auto v=buffer(m.vertices.data(),m.vertices.size()*sizeof(boo::BmeshVertex)), i=buffer(m.indices.data(),m.indices.size()*4), f=buffer(first.data(),first.size()*4);', '                double gapBuffers=gapNow(); auto v=buffer(m.vertices.data(),m.vertices.size()*sizeof(boo::BmeshVertex)), i=buffer(m.indices.data(),m.indices.size()*4), f=buffer(first.data(),first.size()*4); fprintf(stderr,"BSSGAP stage=police_buffers ms=%.3f\\n",gapNow()-gapBuffers);')
replace(m,'            if(it==_glassBoxes.end()){', '            if(it==_glassBoxes.end()){ double gapBounds=gapNow();')
replace(m,'                it=_glassBoxes.emplace(key,box).first;', '                it=_glassBoxes.emplace(key,box).first; fprintf(stderr,"BSSGAP stage=glass_bounds ms=%.3f\\n",gapNow()-gapBounds);')
m='platform/mac-film-integration/FilmPipeline.swift'
replace(m,'final class TaipeiPipeline {', '''final class TaipeiPipeline {
    // Experiment only: view is paused until this worker exclusively finishes.
    func gapPrewarm(_ completion:@escaping (String)->Void) {
        guard let renderer=originalOpaque else { completion("no source renderer"); return }
        DispatchQueue.global(qos:.userInitiated).async {
            let start=ProcessInfo.processInfo.systemUptime
            do { try renderer.prepareExtendedGlass(82,width:1920,height:1080)
                let ms=1000*(ProcessInfo.processInfo.systemUptime-start)
                DispatchQueue.main.async { completion(String(format:"ok %.3f ms",ms)) }
            } catch { DispatchQueue.main.async { completion("error: \\(error)") } }
        }
    }''')
replace(m,'        if wantExtended {\n            if let renderer=originalOpaque, glassSnapshot != nil {', '        if wantExtended {\n            let gapStart=ProcessInfo.processInfo.systemUptime\n            defer { fputs(String(format:"BSSGAP stage=extended_prepare sec=%.6f ms=%.3f\\n",seconds,1000*(ProcessInfo.processInfo.systemUptime-gapStart)),stderr) }\n            if let renderer=originalOpaque, glassSnapshot != nil {')
m='platform/mac-film-player/main.swift'
replace(m,'        pipeline.prewarmSourceGlass()', '''        if ProcessInfo.processInfo.environment["BOO_GAP_ASYNC"] == "1" {
            let begin=ProcessInfo.processInfo.systemUptime
            pipeline.prewarmSourceGlass()
            fputs(String(format:"BSSGAP stage=async_glass_request ms=%.3f\\n",1000*(ProcessInfo.processInfo.systemUptime-begin)),stderr)
        }''')
replace(m,'        view.delegate = self', '        if ProcessInfo.processInfo.environment["BOO_GAP_PREWARM"] == "1" { view.isPaused=true }\n        view.delegate = self')
replace(m,'        NSApp.activate(ignoringOtherApps: true)', '''        NSApp.activate(ignoringOtherApps: true)
        toggleDirector(nil)
        if ProcessInfo.processInfo.environment["BOO_GAP_PREWARM"] == "1" {
            pipeline.gapPrewarm { [weak self] result in
                fputs("BSSGAP stage=worker_prewarm result=\\(result)\\n",stderr)
                guard let self else { return }
                if !result.hasPrefix("ok") { self.window.close(); return }
                self.view.isPaused=false
            }
        }''')
replace(m,'            lastSubmittedFrame = renderFrame','            let gapEncodeStart=ProcessInfo.processInfo.systemUptime\n            lastSubmittedFrame = renderFrame')
replace(m,'            if let cleanTexture { syphon.publish(cleanTexture,on:command) }','''            if renderSeconds >= 81.7 && renderSeconds < 83.5 {
                fputs(String(format:"BSSGAP stage=frame_encode sec=%.6f ms=%.3f glass=%@\\n",renderSeconds,1000*(ProcessInfo.processInfo.systemUptime-gapEncodeStart),pipeline.extendedGlassStatus),stderr)
                drawable.addPresentedHandler { d in fputs(String(format:"BSSGAP stage=frame_present sec=%.6f time=%.6f\\n",renderSeconds,d.presentedTime),stderr) }
            }
            if let cleanTexture { syphon.publish(cleanTexture,on:command) }''')
replace(m,'                    self.presentedFrames += 1','''                    if self.presentedFrames == 0 {
                        DispatchQueue.main.asyncAfter(deadline:.now()+2) { [weak self] in self?.seek(frame:81*48000+36000) }
                        DispatchQueue.main.asyncAfter(deadline:.now()+7) { [weak self] in self?.window.close() }
                    }
                    self.presentedFrames += 1''')
m='platform/mac-film-player/Info.plist'
replace(m,'org.boosahsah.mac-film-experimental','org.boosahsah.gap-diagnostic')
replace(m,'Boo Sah Sah Experimental','Boo Gap Diagnostic')
def copy(source,dest):
 for p in source.iterdir():
  if p.name=='.git':continue
  rel=str(p.relative_to(root));q=dest/p.name
  if rel in patches:q.write_text(patches[rel])
  elif any(k.startswith(rel+'/') for k in patches):q.mkdir();copy(p,q)
  else:q.symlink_to(p,target_is_directory=p.is_dir())
copy(root,out)
print('Created instrumented scratch checkout:',out)
