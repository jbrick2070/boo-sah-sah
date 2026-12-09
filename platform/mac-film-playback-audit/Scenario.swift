// Pure control flow shared by the audit and its window-free synthetic tests.
struct AuditControlSnapshot {
    var now:Double,clockAvailable:Bool,clockFrame:UInt64,sourceFrame:UInt64,trackFrame:UInt64,presented:Int
    var paused:Bool,ended:Bool,looping:Bool,lastSubmitted:UInt64,playTitle:String
    var seekPresented:Bool,resumePresented:Bool,endPresented:Bool,replayPresented:Bool,loopPresented:Bool
}
struct AuditControlDecision {
    var event:String?=nil,action:String?=nil,failure:String?=nil
}
struct AuditControlScenario {
    private(set) var phase="waiting"
    private var phaseAt:Double=0,startAt:Double=0,heldFilm:UInt64=0,heldTrack:UInt64=0,endTrack:UInt64=0,baselinePresented=0
    init(now:Double){phaseAt=now;startAt=now}
    mutating private func transition(_ name:String,_ now:Double){phase=name;phaseAt=now}
    mutating func step(_ s:AuditControlSnapshot)->AuditControlDecision {
        let age=s.now-phaseAt
        if s.now-startAt>45{return .init(failure:"overall timeout")}
        if age>(phase=="waiting" ? 15:8){return .init(failure:"control step timed out: \(phase)")}
        switch phase {
        case "waiting":
            if s.clockAvailable && s.presented>=3 {transition("pausing",s.now);return .init(event:"startup",action:"pause")}
        case "pausing":
            if age>=0.5 && s.paused {heldFilm=s.sourceFrame;heldTrack=s.trackFrame;transition("paused_hold",s.now)}
        case "paused_hold":
            if age>=0.3 {
                guard s.paused && s.sourceFrame==heldFilm && s.trackFrame==heldTrack else {return .init(failure:"paused transport or song moved")}
                transition("paused_seek",s.now);return .init(event:"pause",action:"seek150")
            }
        case "paused_seek":
            if s.paused && s.sourceFrame==150*48000 && s.clockAvailable && s.clockFrame==150*48000 && s.trackFrame==heldTrack && s.seekPresented {
                baselinePresented=s.presented;transition("resume",s.now);return .init(event:"paused_seek",action:"resume")
            }
        case "resume":
            if s.clockAvailable && s.clockFrame>150*48000 && s.trackFrame>heldTrack && s.presented>baselinePresented && s.resumePresented {
                transition("ending",s.now);return .init(event:"resume",action:"seekEnd")
            }
        case "ending":
            if s.ended && s.clockAvailable && s.clockFrame==360*48000 && s.lastSubmitted==360*48000-1 && s.endPresented {
                guard s.playTitle=="Play Again" else {return .init(failure:"Play Again was not shown")}
                endTrack=s.trackFrame;transition("replay",s.now);return .init(event:"ending",action:"replay")
            }
        case "replay":
            if s.clockAvailable && !s.ended && s.clockFrame<3*48000 && s.trackFrame>endTrack && s.replayPresented {
                transition("loop",s.now);return .init(event:"replay",action:"loopAndSeekEnd")
            }
        case "loop":
            if s.looping && !s.ended && s.clockAvailable && s.clockFrame<3*48000 && s.loopPresented {
                transition("done",s.now);return .init(event:"loop",action:"finish")
            }
        default:return .init(failure:"unknown control phase: \(phase)")
        }
        return .init()
    }
}
