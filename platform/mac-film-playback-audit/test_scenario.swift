import Foundation
@main struct Test {
 static func check(_ b:Bool,_ s:String){if !b {fputs("FAIL: \(s)\n",stderr);exit(1)}}
 static func main(){
  var c=AuditControlScenario(now:0)
  var s=AuditControlSnapshot(now:0,clockAvailable:true,clockFrame:1000,sourceFrame:1500,trackFrame:1200,presented:3,paused:false,ended:false,looping:false,lastSubmitted:0,playTitle:"Pause",seekPresented:false,resumePresented:false,endPresented:false,replayPresented:false,loopPresented:false)
  var d=c.step(s);check(d.event=="startup"&&d.action=="pause","startup")
  s.now=0.6;s.paused=true;_ = c.step(s)
  s.now=1.0;d=c.step(s);check(d.event=="pause"&&d.action=="seek150","pause")
  s.now=1.1;s.sourceFrame=150*48000;s.clockFrame=s.sourceFrame;check(c.step(s).action==nil,"seek requires presented receipt")
  s.seekPresented=true;d=c.step(s);check(d.event=="paused_seek"&&d.action=="resume","paused seek")
  s.now=1.2;s.paused=false;s.clockFrame+=500;s.trackFrame+=500;s.presented+=1;s.resumePresented=true;d=c.step(s);check(d.event=="resume"&&d.action=="seekEnd","resume")
  s.now=1.6;s.ended=true;s.clockFrame=360*48000;s.lastSubmitted=s.clockFrame-1;s.playTitle="Play Again";check(c.step(s).action==nil,"end requires presented receipt");s.endPresented=true;d=c.step(s);check(d.event=="ending"&&d.action=="replay","ending")
  s.now=1.7;s.ended=false;s.clockFrame=500;s.trackFrame+=500;s.replayPresented=true;d=c.step(s);check(d.event=="replay"&&d.action=="loopAndSeekEnd","replay")
  s.now=2;s.looping=true;s.loopPresented=false;s.clockFrame=100;check(c.step(s).action==nil,"loop must require an observed wrap")
  s.now=2.1;s.loopPresented=true;d=c.step(s);check(d.event=="loop"&&d.action=="finish","loop")
  var p=AuditControlScenario(now:0);s=AuditControlSnapshot(now:0,clockAvailable:true,clockFrame:1,sourceFrame:100,trackFrame:10,presented:3,paused:false,ended:false,looping:false,lastSubmitted:0,playTitle:"Pause",seekPresented:false,resumePresented:false,endPresented:false,replayPresented:false,loopPresented:false)
  _=p.step(s);s.now=0.6;s.paused=true;_=p.step(s);s.now=1;s.trackFrame+=1;check(p.step(s).failure != nil,"paused song motion")
  var q=AuditControlScenario(now:0);s.now=16;s.clockAvailable=false;check(q.step(s).failure != nil,"startup timeout")
  print("PASS window-free control scenario: pause, paused seek, resume, end, replay, loop and failure controls")
 }
}
