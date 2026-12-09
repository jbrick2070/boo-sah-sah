#!/usr/bin/env python3
"""Instrument a copy of the real player; fail closed if source anchors drift."""
import pathlib,sys
here=pathlib.Path(__file__).resolve().parent;root=here.parent.parent
source=(root/'platform/mac-film-player/main.swift').read_text();out=pathlib.Path(sys.argv[1])
def once(old,new):
 global source
 if source.count(old)!=1:raise SystemExit('Player instrumentation anchor changed: '+repr(old))
 source=source.replace(old,new,1)
once('        if verify { runVerification() }','        PlaybackAudit.shared.start(self)\n        if verify { runVerification() }')
once('            let submittedFrame = renderFrame','''            let submittedFrame = renderFrame
            let auditID=PlaybackAudit.shared.submitted(frame:clockFrame,renderFrame:renderFrame,timeline:clockTimeline,stream:presented.streamFrame,valid:clockAvailable,ended:audio.filmEnded,looped:presented.looped.boolValue,width:drawable.texture.width,height:drawable.texture.height)''')
once('            command.addCompletedHandler { [weak self] result in','''            command.addCompletedHandler { result in
                PlaybackAudit.shared.completed(id:auditID,ok:result.status == .completed,milliseconds:(result.gpuEndTime-result.gpuStartTime)*1000)
            }
            command.addCompletedHandler { [weak self] result in''')
once('            drawable.addPresentedHandler { [weak self] presented in','''            drawable.addPresentedHandler { drawable in PlaybackAudit.shared.presented(id:auditID,time:drawable.presentedTime) }
            drawable.addPresentedHandler { [weak self] presented in''')
once('} catch {\n    fputs("Film player failed:', '} catch {\n    PlaybackAudit.shared.startupFailed(String(describing:error))\n    fputs("Film player failed:')
once('func windowWillClose(_ notification: Notification) { firstPresentationGate.cancel();syphon.setEnabled(false); audio.stop() }','func windowWillClose(_ notification: Notification) { firstPresentationGate.cancel();PlaybackAudit.shared.closed(self); syphon.setEnabled(false); audio.stop() }')
once('    if !CommandLine.arguments.contains("--verify") && !CommandLine.arguments.contains("--verify-audio") {', '    if ProcessInfo.processInfo.environment["BOO_PLAYBACK_AUDIT_TRACE"] == nil && !CommandLine.arguments.contains("--verify") && !CommandLine.arguments.contains("--verify-audio") {')
out.write_text(source+'\n'+(here/'Scenario.swift').read_text()+'\n'+(here/'Audit.swift').read_text())
print('PASS generated instrumented player source with all required hooks')
