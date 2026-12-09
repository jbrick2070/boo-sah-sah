import CoreAudio

// This file is appended only to a generated verification copy of FilmPlayer.
// Metal callbacks can occur off the main thread, so all trace data is locked.
final class PlaybackAudit {
    static let shared=PlaybackAudit()
    private let lock=NSLock()
    private var frames=[[String:Any]](), events=[[String:Any]](), samples=[[String:Any]]()
    private var metadata=[String:Any](), counter=0, overflow=false, finished=false
    private var timer:Timer?, phase="waiting", phaseAt=ProcessInfo.processInfo.systemUptime, startAt=ProcessInfo.processInfo.systemUptime
    private var controlScenario:AuditControlScenario?
    private var mode=ProcessInfo.processInfo.environment["BOO_PLAYBACK_AUDIT_MODE"] ?? "invalid"
    private let trace=ProcessInfo.processInfo.environment["BOO_PLAYBACK_AUDIT_TRACE"] ?? ""
    private init() {}
    private func withLock<T>(_ body:()->T)->T {lock.lock();defer{lock.unlock()};return body()}
    func submitted(frame:UInt64,renderFrame:UInt64,timeline:UInt64,stream:UInt64,valid:Bool,ended:Bool,looped:Bool,width:Int,height:Int)->Int {
        withLock {
            let id=counter;counter+=1
            if frames.count>=50000 {overflow=true;return id}
            frames.append(["id":id,"film_frame":frame,"render_frame":renderFrame,"timeline":timeline,"stream_frame":stream,
                           "clock_valid":valid,"ended":ended,"looped":looped,"width":width,"height":height,"callback":false,"gpu_status":"pending"])
            return id
        }
    }
    func presented(id:Int,time:Double) {withLock {
        guard id>=0,id<frames.count else {return};frames[id]["callback"]=true
        frames[id]["presented_time"]=time.isFinite ? time : -1
    }}
    func completed(id:Int,ok:Bool,milliseconds:Double) {withLock {
        guard id>=0,id<frames.count else {return};frames[id]["gpu_status"]=ok ? "completed":"failed"
        frames[id]["gpu_ms"]=milliseconds.isFinite ? milliseconds : -1
    }}
    private func sawPresented(timeline:UInt64,_ predicate:([String:Any])->Bool)->Bool {withLock {
        frames.contains {f in
            guard (f["timeline"] as? UInt64)==timeline, (f["callback"] as? Bool)==true,
                  (f["gpu_status"] as? String)=="completed", let time=f["presented_time"] as? Double, time>0 else {return false}
            return predicate(f)
        }
    }}
    private func device()->(Int32,UInt32,Double) {
        var address=AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var id:AudioObjectID=0,size=UInt32(MemoryLayout<AudioObjectID>.size)
        let status=AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size,&id)
        guard status==noErr && id != 0 else {return (status,id,0)}
        var rate:Float64=0;size=UInt32(MemoryLayout<Float64>.size)
        address=AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyNominalSampleRate,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        let rateStatus=AudioObjectGetPropertyData(id,&address,0,nil,&size,&rate)
        return (status,id,rateStatus == noErr && rate.isFinite ? rate : 0)
    }
    private func event(_ name:String,_ ok:Bool,_ detail:String="") {withLock{events.append(["name":name,"ok":ok,"detail":detail,"uptime":ProcessInfo.processInfo.systemUptime])}}
    private func sample(_ p:FilmPlayer) {
        let (status,id,rate)=device(), latency=p.audio.reportedOutputPresentationLatency
        let visible=p.window.isVisible && p.window.occlusionState.contains(.visible) && p.window.screen != nil
        var record:[String:Any]=["uptime":ProcessInfo.processInfo.systemUptime,"device_status":Int(status),"device_id":Int(id),"device_nominal_rate":rate,
            "latency_seconds":latency.isFinite ? latency : -1,"timing_invalid":p.audio.presentationTimingInvalid,"visible":visible,
            "film_frame":p.clockFrame,"source_frame":p.audio.filmFrame,"track_frame":p.audio.trackFrame,"clock_available":p.clockAvailable,
            "muted":p.audio.isMuted || p.audio.outputVolume == 0,"ended":p.audio.filmEnded,"paused":p.audio.isPaused,"looping":p.audio.isLooping,
            "selected_slot":p.audio.selectedSlot,"active_slot":p.audio.activeSlot,
            "underrun_frames":p.audio.underrunFrames,"decoder_failures":p.audio.decoderFailures,
            "director_enabled":p.directorEnabled,"director_failure":p.directorInitFailure ?? "",
            "source_opaque":p.pipeline.originalOpaqueStatus,"source_city":p.pipeline.originalCityStatus,
            "source_glass":p.pipeline.originalGlassStatus,"source_extended_glass":p.pipeline.extendedGlassStatus,"source_facades":p.pipeline.originalFacadeStatus,
            "source_city_motion":p.pipeline.originalCityMotionStatus,
            "source_tensor":p.pipeline.originalTensorStatus,"codec":p.codecLabel(p.lastCompletedCodecStatus),
            "particles":String(describing:p.lastCompletedParticleStatus)]
#if BOO_ORIGINAL_RAY_OVERLAY
        record["source_ray"]=p.rayPlayerStatus.description
        record["source_path"]=p.rayPlayerStatus.pathDescription
#endif
        withLock{samples.append(record)}
    }
    func start(_ p:FilmPlayer) {
        guard !trace.isEmpty && (mode=="full" || mode=="controls") else {fputs("AUDIT FAIL: missing configuration\n",stderr);exit(2)}
        let (_,id,rate)=device()
        metadata=["os":ProcessInfo.processInfo.operatingSystemVersionString,"gpu":p.pipeline.device.name,"audio_device_id":Int(id),"audio_nominal_rate":rate,
                  "muted":p.audio.isMuted || p.audio.outputVolume == 0,"screen_maximum_fps":p.window.screen?.maximumFramesPerSecond ?? 0,
                  "first_presentation_gate_requested":p.firstPresentationGateEnabled,
                  "offline_audio_reference_passed":ProcessInfo.processInfo.environment["BOO_AUDIT_OFFLINE_AUDIO_PASSED"] == "1",
                  "source_requested":!(ProcessInfo.processInfo.environment["BOO_ORIGINAL_OPAQUE_DIR"] ?? "").isEmpty,
                  "director_requested":ProcessInfo.processInfo.environment["BOO_AUDIT_DIRECTOR"] == "1",
                  "extended_glass_requested":ProcessInfo.processInfo.environment["BOO_ORIGINAL_GLASS_EXTENDED"] == "1",
                  "facades_requested":ProcessInfo.processInfo.environment["BOO_ORIGINAL_FACADES"] == "1",
                  "lights_requested":ProcessInfo.processInfo.environment["BOO_ORIGINAL_PRACTICAL_LIGHTS"] == "1",
                  "city_motion_requested":ProcessInfo.processInfo.environment["BOO_ORIGINAL_CITY_MOTION"] == "1",
                  "ray_requested":ProcessInfo.processInfo.environment["BOO_ALLOW_PARTIAL_RAY_SCENE"] == "1",
                  "path_level":Int(ProcessInfo.processInfo.environment["BOO_ORIGINAL_PATH_LEVEL"] ?? "0") ?? 0,
                  "description":"Actual instrumented player; callback timing and source-head estimates, not acoustic A/V sync."]
        if ProcessInfo.processInfo.environment["BOO_AUDIT_DIRECTOR"] == "1" {p.toggleDirector(nil)}
        startAt=ProcessInfo.processInfo.systemUptime;phaseAt=startAt
        if mode=="controls" {controlScenario=AuditControlScenario(now:startAt)}
        timer=Timer.scheduledTimer(withTimeInterval:0.1,repeats:true){[weak p] _ in guard let p else{return};self.step(p)}
    }
    private func change(_ name:String){phase=name;phaseAt=ProcessInfo.processInfo.systemUptime}
    private func fail(_ p:FilmPlayer,_ reason:String){event(mode == "controls" ? (controlScenario?.phase ?? phase) : phase,false,reason);finish(p,"failed",reason)}
    private func step(_ p:FilmPlayer) {
        guard !finished else{return};let now=ProcessInfo.processInfo.systemUptime,age=now-phaseAt
        if p.firstDrawError != nil {fail(p,"renderer failure: \(p.firstDrawError ?? "unknown")");return}
        if now-startAt > (mode=="full" ? 390 : 45) {fail(p,"overall timeout");return}
        if mode=="full" {
            if phase != "waiting" && phase != "drain" {sample(p)}
            if phase=="waiting" {
                if p.clockAvailable && p.presentedFrames>=3 {sample(p);event("startup",true);change("playing")}
                else if age>15 {fail(p,"no valid presentation clock or drawable callbacks during startup")}
            } else if phase=="playing" && p.audio.filmEnded && p.clockFrame>=360*48000 {
                p.view.isPaused=true;event("ending",true);change("drain")
            } else if phase=="drain" && age>=2 {finish(p,"complete","")}
            return
        }
        if phase=="drain" {if age>=2 {finish(p,"controls_complete","")};return}
        if controlScenario?.phase != "waiting" {sample(p)}
        if p.audio.filmEnded {p.refreshControls()}
        let snap=AuditControlSnapshot(now:now,clockAvailable:p.clockAvailable,clockFrame:p.clockFrame,sourceFrame:p.audio.filmFrame,
            trackFrame:p.audio.trackFrame,presented:p.presentedFrames,paused:p.audio.isPaused,ended:p.audio.filmEnded,
            looping:p.audio.isLooping,lastSubmitted:p.lastSubmittedFrame,playTitle:p.play.title,
            seekPresented:sawPresented(timeline:p.clockTimeline){($0["film_frame"] as? UInt64)==150*48000},
            resumePresented:sawPresented(timeline:p.clockTimeline){let f=($0["film_frame"] as? UInt64) ?? 0;return f>150*48000 && f<153*48000},
            endPresented:sawPresented(timeline:p.clockTimeline){($0["film_frame"] as? UInt64)==360*48000},
            replayPresented:sawPresented(timeline:p.clockTimeline){(($0["film_frame"] as? UInt64) ?? UInt64.max)<3*48000},
            loopPresented:sawPresented(timeline:p.clockTimeline){($0["looped"] as? Bool)==true})
        guard var scenario=controlScenario else {fail(p,"control scenario unavailable");return}
        let decision=scenario.step(snap);controlScenario=scenario
        if let reason=decision.failure {fail(p,reason);return}
        if let name=decision.event {if name=="startup" {sample(p)};event(name,true)}
        switch decision.action {
        case "pause":p.togglePause(nil)
        case "seek150":p.seek(seconds:150)
        case "resume":p.togglePause(nil)
        case "seekEnd":p.seek(seconds:359.7)
        case "replay":p.togglePause(nil)
        case "loopAndSeekEnd":p.toggleLoop(nil);p.seek(seconds:359.7)
        case "finish":p.view.isPaused=true;change("drain")
        case nil:break
        default:fail(p,"unknown control action")
        }
    }
    func closed(_ p:FilmPlayer) {if !finished {fail(p,"audit window was closed before completion")}}
    func startupFailed(_ message:String) {
        guard !trace.isEmpty else{return}
        let data:[String:Any]=["schema":1,"mode":mode,"metadata":metadata,"frames":[],"events":[],"samples":[],
            "finish":["reason":"startup_failed","detail":message,"draw_error":message,"underrun_frames":0,"decoder_failures":0]]
        if let out=try? JSONSerialization.data(withJSONObject:data,options:[.sortedKeys]) {try? out.write(to:URL(fileURLWithPath:trace),options:.atomic)}
    }
    private func finish(_ p:FilmPlayer,_ reason:String,_ detail:String) {
        guard !finished else{return};finished=true;timer?.invalidate();p.view.isPaused=true
        let data:[String:Any]=withLock{["schema":1,"mode":mode,"metadata":metadata,"frames":frames,"events":events,"samples":samples,
            "finish":["reason":reason,"detail":detail,"draw_error":p.firstDrawError ?? "","underrun_frames":p.audio.underrunFrames,
                      "decoder_failures":p.audio.decoderFailures,"overflow":overflow,"film_frame":p.clockFrame,"last_submitted_frame":p.lastSubmittedFrame]]}
        do {let out=try JSONSerialization.data(withJSONObject:data,options:[.sortedKeys]);try out.write(to:URL(fileURLWithPath:trace),options:.atomic)}
        catch {fputs("AUDIT TRACE ERROR: \(error)\n",stderr)}
        p.audio.stop();p.window.close();NSApp.terminate(nil)
    }
}
