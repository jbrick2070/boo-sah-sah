#!/usr/bin/env python3
"""Instrument the production opt-in gate in an already instrumented player copy."""
import pathlib,sys
if len(sys.argv)!=3:raise SystemExit('usage: make_gate.py instrumented-main.swift output-main.swift')
s=pathlib.Path(sys.argv[1]).read_text()
def once(before,after):
 global s
 if s.count(before)!=1:raise SystemExit('gate instrumentation anchor changed: '+repr(before))
 s=s.replace(before,after,1)
once('''    var firstPresentationGate = StartupGate()''','''    let startupMode = ProcessInfo.processInfo.environment["BOO_STARTUP_MODE"] ?? "gate"
    var firstPresentationGate = StartupGate()''')
once('''        PlaybackAudit.shared.start(self)
        if verify''','''        PlaybackAudit.shared.start(self)
        if startupMode == "gate-pause" || startupMode == "gate-pause-seek" || startupMode == "gate-pause-cancel" { togglePause(nil) }
        if startupMode == "gate-seek" || startupMode == "gate-pause-seek" { seek(frame:150*48000) }
        if startupMode == "gate-cancel" {
            view.isPaused=true
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { [weak self] in self?.window.close() }
        }
        if verify''')
once('''                    if self.firstPresentationGateEnabled && self.firstPresentationGate.observePresentedTime(presentedTime) {
                        if submittedFrame''','''                    if self.firstPresentationGateEnabled && self.firstPresentationGate.observePresentedTime(presentedTime) {
                        PlaybackAudit.shared.gateEvent("gate_first_presented",self,presentedTime,submittedFrame)
                        if submittedFrame''')
once('''                            else { self.audio.isPaused=true;self.refreshControls() }''','''                            else {
                                self.audio.isPaused=true;self.refreshControls()
                                if self.startupMode == "gate-pause" || self.startupMode == "gate-pause-seek" || self.startupMode == "gate-pause-cancel" {
                                    DispatchQueue.main.asyncAfter(deadline:.now()+0.3) { [weak self] in
                                        guard let self, self.firstPresentationGate.state == .released else { return }
                                        PlaybackAudit.shared.gateEvent("gate_pause_hold",self,0,0)
                                        let expected:UInt64 = self.startupMode == "gate-pause-seek" ? 150*48000 : 0
                                        if self.firstPresentationAudioStarted || self.audio.filmFrame != 0 || self.audio.trackFrame != 0 || !self.audio.isPaused || self.clockFrame != expected {
                                            self.firstDrawError="Pre-start pause or seek did not hold"
                                        } else if self.startupMode == "gate-pause-cancel" { self.window.close() }
                                        else { self.togglePause(nil) }
                                    }
                                }
                            }''')
once('''firstPresentationGate.toggleBeforePresentation();audio.isPaused = !firstPresentationGate.wantsPlayback;refreshControls();return''','''firstPresentationGate.toggleBeforePresentation();audio.isPaused = !firstPresentationGate.wantsPlayback;refreshControls();PlaybackAudit.shared.gateEvent("gate_toggle_before",self,0,0);return''')
once('''            startAudioAfterFirstPresentation();refreshControls();return''','''            startAudioAfterFirstPresentation();PlaybackAudit.shared.gateEvent("gate_resume",self,0,0);refreshControls();return''')
once('''if firstPresentationGateEnabled && firstPresentationGate.deferSeek(frame) { return }''','''if firstPresentationGateEnabled && firstPresentationGate.deferSeek(frame) { PlaybackAudit.shared.gateEvent("gate_deferred_seek",self,0,frame);return }''')
once('''func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }''','''func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !(startupMode == "gate-cancel" || startupMode == "gate-pause-cancel") }''')
once('''func windowWillClose(_ notification: Notification) { firstPresentationGate.cancel();PlaybackAudit.shared.closed(self); syphon.setEnabled(false); audio.stop() }''','''func windowWillClose(_ notification: Notification) {
        firstPresentationGate.cancel();view.isPaused=true;PlaybackAudit.shared.gateEvent("gate_window_closed",self,0,0)
        syphon.setEnabled(false);audio.stop()
        if startupMode == "gate-cancel" || startupMode == "gate-pause-cancel" {
            DispatchQueue.main.asyncAfter(deadline:.now()+2) { [weak self] in guard let self else { return };PlaybackAudit.shared.closed(self) }
        } else { PlaybackAudit.shared.closed(self) }
    }''')
once('''height:drawable.texture.height)''','''height:drawable.texture.height,gateState:firstPresentationGateEnabled ? String(describing:firstPresentationGate.state) : "disabled",audioStarted:firstPresentationAudioStarted,sourceFrame:audio.filmFrame,trackFrame:audio.trackFrame)''')
once('''looped:Bool,width:Int,height:Int)->Int {''','''looped:Bool,width:Int,height:Int,gateState:String,audioStarted:Bool,sourceFrame:UInt64,trackFrame:UInt64)->Int {''')
once('''"clock_valid":valid,"ended":ended,"looped":looped,"width":width,"height":height,"callback":false,"gpu_status":"pending"])''','''"clock_valid":valid,"ended":ended,"looped":looped,"width":width,"height":height,"callback":false,"gpu_status":"pending",
                           "gate_state":gateState,"audio_started":audioStarted,"source_frame":sourceFrame,"track_frame":trackFrame])''')
s+='''
extension PlaybackAudit {
    func gateEvent(_ name:String,_ p:FilmPlayer,_ time:Double,_ frame:UInt64) {
        withLock { events.append(["name":name,"ok":true,"uptime":ProcessInfo.processInfo.systemUptime,
            "presented_time":time,"frame":frame,"film_frame":p.audio.filmFrame,"track_frame":p.audio.trackFrame,
            "clock_frame":p.clockFrame,"audio_started":p.firstPresentationAudioStarted,"desired_play":p.firstPresentationGate.wantsPlayback,"state":String(describing:p.firstPresentationGate.state)]) }
    }
}
'''
pathlib.Path(sys.argv[2]).write_text(s)
print('PASS production gate instrumentation anchors')
