import Foundation
import Metal

func require(_ condition:@autoclosure () -> Bool,_ message:String) {
    if !condition() { fputs("SYPHON LIFECYCLE FAIL: \(message)\n",stderr); exit(1) }
}
func waitFor(_ condition:() -> Bool) -> Bool {
    let deadline=Date().addingTimeInterval(5)
    while !condition() && Date()<deadline { RunLoop.current.run(until:Date().addingTimeInterval(0.01)) }
    return condition()
}

guard let device=MTLCreateSystemDefaultDevice(),let queue=device.makeCommandQueue() else { fatalError("Metal unavailable") }
let output=FilmSyphonOutput(device:device,name:"Boo Sah Sah Lifecycle \(UUID().uuidString)")
func texture(_ width:Int,_ height:Int) -> MTLTexture {
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    desc.storageMode = .shared; desc.usage = [.shaderRead,.renderTarget]
    return device.makeTexture(descriptor:desc)!
}
require(!output.enabled && output.technologyStatus.contains("Off"),"output is not off by default")
output.setEnabled(true)
require(output.enabled && output.failure == nil && output.generation==1,"could not enable first server")
let first=queue.makeCommandBuffer()!
output.publish(texture(64,36),on:first)
let ignored=queue.makeCommandBuffer()!
output.publish(texture(64,36),on:ignored)
require(output.skippedBusy==1,"second in-flight frame was not skipped")
output.invalidateForSeek()
require(output.isRetiring && output.generation==1,"seek did not wait for old GPU frame")
output.publish(texture(64,36),on:ignored)
first.commit()
require(waitFor { !output.isRetiring && output.generation==2 },"seek did not start a fresh server after draining")
require(output.completed==0,"old timeline completion leaked into fresh generation")
let resized=queue.makeCommandBuffer()!
output.publish(texture(128,72),on:resized)
resized.commit()
require(waitFor { output.completed==1 },"resized GPU publication did not complete")
require(output.failure == nil && output.technologyStatus.contains("receipt and OBS interoperability are not verified"),"status overstates delivery or reports a failure")
let final=queue.makeCommandBuffer()!
output.publish(texture(128,72),on:final)
output.setEnabled(false)
require(!output.enabled && output.isRetiring,"disable did not defer while publication in flight")
final.commit()
require(waitFor { !output.isRetiring },"disable did not finish after outstanding work")
require(output.technologyStatus.contains("Off"),"disabled status missing")
print("PASS: opt-in, bounded in-flight publication, resize submission, seek generation reset and deferred stop")
