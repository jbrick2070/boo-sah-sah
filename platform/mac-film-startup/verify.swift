import Foundation
@main struct Verify {
 static func main() {
  func check(_ ok: @autoclosure () -> Bool,_ why:String){if !ok(){fputs("FAIL startup gate: \(why)\n",stderr);exit(1)}}
  var a=StartupGate();check(a.state == .waiting && a.wantsPlayback,"default intent")
  for value in [0.0,-1.0,Double.nan,Double.infinity] {check(!a.observePresentedTime(value) && a.state == .waiting,"invalid timestamp released gate")}
  check(a.observePresentedTime(1) && a.state == .released && a.wantsPlayback,"valid first frame did not release")
  check(!a.observePresentedTime(2),"duplicate callback released twice")
  var b=StartupGate();b.toggleBeforePresentation();check(!b.wantsPlayback && b.observePresentedTime(2) && !b.wantsPlayback,"user pause was lost")
  var c=StartupGate();c.toggleBeforePresentation();c.toggleBeforePresentation();check(c.observePresentedTime(3) && c.wantsPlayback,"double toggle did not restore play")
  var d=StartupGate();d.cancel();check(!d.observePresentedTime(4) && d.state == .cancelled,"closed player resumed")
  var e=StartupGate();check(e.observePresentedTime(5),"release before cancel");e.cancel();check(e.state == .cancelled && !e.observePresentedTime(6),"late callback after close resumed")
  var f=StartupGate();check(f.deferSeek(80) && f.deferSeek(150) && f.takeDeferredSeek()==nil,"seek should wait for presentation");check(f.observePresentedTime(7) && f.takeDeferredSeek()==150 && f.takeDeferredSeek()==nil,"latest deferred seek not applied once");check(!f.deferSeek(7),"released seek was incorrectly deferred")
  var g=StartupGate();check(g.deferSeek(5),"defer before cancellation");g.cancel();check(g.takeDeferredSeek()==nil,"cancelled seek was released")
  print("PASS startup policy: strict positive presentation, pause intent, duplicate callbacks and cancellation")
 }
}
