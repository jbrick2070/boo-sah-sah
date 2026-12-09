import Foundation
import Metal

// All control methods are called on the render/view owner thread. Syphon's
// completion callback returns to that thread before lifecycle state changes.
final class FilmSyphonOutput {
    private let device: MTLDevice
    private let name: String
    private var publisher: GraphSyphonPublisher?
    private var inFlight = false
    private var retirePending = false
    private(set) var enabled = false
    private(set) var completed: UInt64 = 0
    private(set) var skippedBusy: UInt64 = 0
    private(set) var failure: String?
    private(set) var generation: UInt64 = 0

    init(device: MTLDevice, name: String = "Boo Sah Sah Clean Film") {
        self.device=device; self.name=name
    }
    var hasClients: Bool { publisher?.hasClients ?? false }
    var isRetiring: Bool { retirePending }
    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled=value; requestRetirement()
    }
    // Retire the server rather than letting a pre-seek in-flight frame become
    // the first frame on the new timeline. Receivers may hold an old image or
    // need to reconnect; Syphon does not provide a universal display flush.
    func invalidateForSeek() { if enabled { requestRetirement() } }
    private func requestRetirement() {
        retirePending=true
        if !inFlight { finishRetirement() }
    }
    private func finishRetirement() {
        publisher?.stop(); publisher=nil; retirePending=false; completed=0; failure=nil
        guard enabled else { return }
        generation &+= 1
        publisher=GraphSyphonPublisher(name:name,device:device)
        if publisher == nil { failure="Could not create the Syphon server" }
    }
    // The command buffer must always be committed after an accepted submission.
    // Holding one publication at a time bounds the extra in-flight work.
    func publish(_ texture: MTLTexture, on command: MTLCommandBuffer) {
        guard enabled && !retirePending, let publisher else { return }
        guard !inFlight else { skippedBusy &+= 1; return }
        guard !texture.isFramebufferOnly, texture.pixelFormat == .bgra8Unorm else {
            failure="Clean canvas is not a readable BGRA8 texture"; return
        }
        inFlight=true
        publisher.publish(texture,commandBuffer:command)
        command.addCompletedHandler { [self] result in
            DispatchQueue.main.async {
                self.inFlight=false
                if result.status == .completed { self.completed &+= 1 }
                else { self.failure=result.error?.localizedDescription ?? "Syphon GPU command failed" }
                if self.retirePending { self.finishRetirement() }
            }
        }
    }
    var technologyStatus: String {
        if retirePending {
            return enabled ? "Syphon clean output — Resetting: waiting for the prior GPU frame; clients may need to reconnect."
                           : "Syphon clean output — Stopping: waiting for the prior GPU frame before retiring the server."
        }
        if !enabled { return "Syphon clean output — Off: optional local sharing is disabled." }
        if let failure { return "Syphon clean output — Unavailable: \(failure)." }
        if completed == 0 { return "Syphon clean output — Enabled: waiting for a GPU-completed publication." }
        let client = hasClients ? "a client is connected" : "no client is detected"
        return "Syphon clean output — GPU-completed: \(completed) publications, \(client); receipt and OBS interoperability are not verified."
    }
}
