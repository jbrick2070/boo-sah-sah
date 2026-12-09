import Foundation
@main struct Test {
 static func main() throws {
  let cues=try FilmTensorCueSheet(url:URL(fileURLWithPath:CommandLine.arguments[1]));let sample:Int64=105*48000, timeline:UInt64=9
  func stamp(_ sample:Int64,_ timeline:UInt64,_ token:UInt64,_ midnight:Bool)->FilmTensorStamp { FilmTensorStamp(sample:sample,timeline:timeline,editionToken:token,midnight:midnight) }
  func check(_ ok: @autoclosure ()->Bool,_ label:String){if !ok(){fputs("FAIL tensor guard: \(label)\n",stderr);exit(1)}}
  let family=stamp(sample,timeline,0,false),night=stamp(sample,timeline,3,true),familyAgain=stamp(sample,timeline,4,false)
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:0,live:family,camera:family)==cues.phase(sample:sample,midnight:false),"Family phase")
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:3,live:night,camera:night)==cues.phase(sample:sample,midnight:true),"Midnight phase")
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:4,live:familyAgain,camera:familyAgain)==cues.phase(sample:sample,midnight:false),"new Family phase")
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:4,live:family,camera:family)==nil,"old Family generation accepted")
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:3,live:night,camera:family)==nil,"mixed camera edition accepted")
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:3,live:stamp(sample,timeline,3,false),camera:night)==nil,"inconsistent edition bit accepted")
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:3,live:night,camera:stamp(sample,timeline+1,3,true))==nil,"stale seek timeline accepted")
  check(cues.guardedPhase(sample:sample,timeline:timeline,editionToken:3,live:night,camera:stamp(sample-1,timeline,3,true))==nil,"stale frame accepted")
  check(cues.guardedPhase(sample:-1,timeline:timeline,editionToken:0,live:family,camera:family)==nil,"out-of-range sample accepted")
  print("PASS tensor Family/Midnight phase and stale frame, timeline, bit and edition-generation guards")
 }
}
