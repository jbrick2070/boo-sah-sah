import Foundation

@main struct Verify {
    static func main() throws {
        let url=URL(fileURLWithPath:CommandLine.arguments[1])
        let data=try Data(contentsOf:url)
        let nav=try FilmNavigation(data:data)
        let scenes=nav.sheet.scenes
        func check(_ value: @autoclosure () -> Bool,_ label:String) {
            guard value() else { fputs("FAIL navigation: \(label)\n",stderr); exit(1) }
        }
        check(abs(FilmPlaybackVolume.adjusting(0.5,direction:1)-0.55)<0.00001,"volume increase")
        check(abs(FilmPlaybackVolume.adjusting(0.5,direction:-1)-0.45)<0.00001,"volume decrease")
        check(FilmPlaybackVolume.adjusting(0,direction:-1)==0 && FilmPlaybackVolume.adjusting(1,direction:1)==1,"volume boundary clamp")
        check(FilmPlaybackVolume.adjusting(.nan,direction:1)==0,"invalid volume")
        for (index,scene) in scenes.enumerated() {
            let previous=scenes[(index+scenes.count-1)%scenes.count].startSample
            let next=scenes[(index+1)%scenes.count].startSample
            for sample in [scene.startSample,scene.endSample-1] {
                check(nav.actTarget(frame:sample,direction:-1)==previous,"previous act \(index) at \(sample)")
                check(nav.actTarget(frame:sample,direction:1)==next,"next act \(index) at \(sample)")
            }
        }
        check(nav.actTarget(frame:nav.sheet.duration,direction:1)==0,"next wraps at film end")
        check(nav.actTarget(frame:0,direction:-1)==scenes.last!.startSample,"previous wraps at beginning")
        check(nav.offsetTarget(frame:48_000,samples:-96_000)==0,"backward clamp")
        check(nav.offsetTarget(frame:nav.sheet.duration-100,samples:96_000)==nav.sheet.duration-1,"forward clamp")
        check(nav.offsetTarget(frame:480_000,samples:-96_000)==384_000,"two-second back")
        check(nav.offsetTarget(frame:480_000,samples:480_000)==960_000,"ten-second forward")
        check(nav.stepTarget(frame:48_000,direction:1,paused:false)==nil,"playing step ignored")
        check(nav.stepTarget(frame:48_000,direction:1,paused:true)==48_800,"paused frame forward")
        check(nav.stepTarget(frame:48_000,direction:-1,paused:true)==47_200,"paused frame back")
        check(nav.stepTarget(frame:0,direction:-1,paused:true)==0,"paused frame beginning clamp")
        var state=NavigationSeekState()
        state.requested(frame:48_800,timeline:1)
        let second=nav.stepTarget(frame:state.frame(presented:48_000),direction:1,paused:true)!
        state.requested(frame:second,timeline:2)
        state.acknowledged(timeline:1)
        check(state.frame(presented:48_800)==49_600,"stale receipt cannot clear latest repeated seek")
        state.acknowledged(timeline:2)
        check(state.frame(presented:49_600)==49_600 && state.pending == nil,"latest receipt clears pending seek")
        var json=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        json["sample_rate"]=44100
        let bad=try JSONSerialization.data(withJSONObject:json)
        do { _=try FilmNavigation(data:bad); check(false,"invalid sample rate accepted") } catch {}
        json=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        var changed=json["scenes"] as! [[String:Any]];changed[1]["start_sample"]=1;json["scenes"]=changed
        do { _=try FilmNavigation(data:JSONSerialization.data(withJSONObject:json)); check(false,"non-contiguous cues accepted") } catch {}
        print("PASS seven original act boundaries, wrapping, seek intervals, paused stepping, queued seeks and invalid cues")
    }
}
