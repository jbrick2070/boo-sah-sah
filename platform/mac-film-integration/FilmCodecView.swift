import Foundation
import Metal

enum FilmCodecMode { case off, monitor, fullscreen }
enum FilmCodecStatus {
    case off
    case waitingForCue
    case fallback(String)
    case hardware(sequence: UInt64, age: UInt64)
}
private struct CodecPresentConstants { var mode: UInt32; var hardware: UInt32 }

// Single-threaded render/control API. Codec initialization and processing run
// on workers; the render path never waits for hardware or GPU completion.
final class FilmCodecView {
    private let device: MTLDevice
    private let library: MTLLibrary
    private let replaceLeases: Bool
    private let fallback: MTLComputePipelineState
    private let scale: MTLComputePipelineState
    private let present: MTLRenderPipelineState
    private let codecInput: MTLTexture
    private let substitute: MTLTexture
    private let displayCache: MTLTexture
    private var mailbox: CodecMailbox?
    private var initFailure: String?
    private var submissionFailure: String?
    private var initializationStarted = false
    private var clean: MTLTexture?
    private var sequence: UInt64 = 0
    private var cachedSequence: UInt64?
    private var renderQueue: MTLCommandQueue?
    private var lastFilmFrame: Int64?
    private var active = false
    private(set) var status: FilmCodecStatus = .off
    private(set) var acceptedReplacements=0
    private(set) var busyReplacements=0

    init(device: MTLDevice, library: MTLLibrary, forceFallback: Bool = false, readyMailbox: CodecMailbox? = nil, replaceLeases: Bool = true) throws {
        self.device=device; self.library=library; self.replaceLeases=replaceLeases
        guard let fallbackFunc=library.makeFunction(name:"codecSubstitute"),
              let scaleFunc=library.makeFunction(name:"resample"),
              let vertex=library.makeFunction(name:"codecPresentVertex"),
              let fragment=library.makeFunction(name:"codecPresentFragment") else { throw PreviewError("Codec display kernels are unavailable.") }
        fallback=try device.makeComputePipelineState(function:fallbackFunc)
        scale=try device.makeComputePipelineState(function:scaleFunc)
        let rp=MTLRenderPipelineDescriptor(); rp.vertexFunction=vertex; rp.fragmentFunction=fragment
        rp.colorAttachments[0].pixelFormat = .bgra8Unorm
        present=try device.makeRenderPipelineState(descriptor:rp)
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:1280,height:720,mipmapped:false)
        d.storageMode = .private; d.usage = [.shaderRead,.shaderWrite]
        guard let input=device.makeTexture(descriptor:d), let fallbackTexture=device.makeTexture(descriptor:d),
              let cache=device.makeTexture(descriptor:d) else { throw PreviewError("Codec staging textures are unavailable.") }
        codecInput=input; substitute=fallbackTexture; displayCache=cache
        mailbox=readyMailbox
        if forceFallback { initFailure="Shader substitute explicitly selected"; initializationStarted=true }
        else if readyMailbox != nil { initializationStarted=true }
    }
    private func beginInitialization() {
        if !initializationStarted {
            initializationStarted=true
            DispatchQueue.global(qos:.userInitiated).async { [self, device, library] in
                let candidate: CodecMailbox?
                let reason: String?
                do {
                    candidate=try CodecMailbox(device:device, library:library, inputWidth:1280, inputHeight:720, pixelFormat:.bgra8Unorm)
                    reason=nil
                } catch { candidate=nil; reason=String(describing:error) }
                DispatchQueue.main.async { [self] in mailbox=candidate; initFailure=reason }
            }
        }
    }
    private func currentMailbox() -> (CodecMailbox?,String?) {
        return (mailbox,initFailure)
    }
    func invalidate() {
        let (box,_)=currentMailbox(); _=box?.invalidate()
        lastFilmFrame=nil; cachedSequence=nil
    }
    private func target(width:Int,height:Int) throws -> MTLTexture {
        if let clean, clean.width==width && clean.height==height { return clean }
        invalidate()
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
        d.storageMode = .private; d.usage = [.renderTarget,.shaderRead]
        guard let result=device.makeTexture(descriptor:d) else { throw PreviewError("Could not allocate codec clean canvas.") }
        clean=result; return result
    }
    private func compute(_ command:MTLCommandBuffer, state:MTLComputePipelineState, source:MTLTexture, destination:MTLTexture) throws {
        guard let enc=command.makeComputeCommandEncoder() else { throw PreviewError("Could not create codec compute pass.") }
        enc.setComputePipelineState(state); enc.setTexture(source,index:0); enc.setTexture(destination,index:1)
        enc.dispatchThreads(MTLSize(width:destination.width,height:destination.height,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:8,depth:1)); enc.endEncoding()
    }
    // The caller must commit this buffer whenever this method returns successfully.
    func encode(_ command:MTLCommandBuffer, destination:MTLRenderPassDescriptor, filmFrame:Int64, mode:FilmCodecMode,
                renderClean:(MTLRenderPassDescriptor) throws -> Void) throws -> FilmCodecStatus {
        let inCue=filmFrame>=245*48000 && filmFrame<275*48000
        let enabled = mode == .fullscreen || (mode == .monitor && inCue)
        if !enabled {
            if active { invalidate(); active=false }
            status = mode == .monitor ? .waitingForCue : .off
            try renderClean(destination); return status
        }
        if let last=lastFilmFrame, filmFrame<last || filmFrame-last>4800 { invalidate() }
        active=true; lastFilmFrame=filmFrame
        if let renderQueue, renderQueue !== command.commandQueue { throw PreviewError("Codec view requires a single ordered render queue.") }
        renderQueue=command.commandQueue
        beginInitialization()
        guard let destinationTexture=destination.colorAttachments[0].texture else { throw PreviewError("Codec output is unavailable.") }
        let canvas=try target(width:destinationTexture.width,height:destinationTexture.height)
        let cleanPass=MTLRenderPassDescriptor(); cleanPass.colorAttachments[0].texture=canvas
        cleanPass.colorAttachments[0].loadAction = .dontCare; cleanPass.colorAttachments[0].storeAction = .store
        try renderClean(cleanPass)
        sequence += 1
        let (box,reason)=currentMailbox()
        let minSequence=sequence>2 ? sequence-2 : 1
        var frame=box?.tryAcquire(atLeastSequence:minSequence)
        if let candidate=frame, let box, candidate.generation != box.generation {
            box.discardUnusedFrame(candidate); frame=nil
        }
        var leased=frame != nil
        defer { if leased, let box, let frame { box.discardUnusedFrame(frame) } }
        let effect: MTLTexture
        var hardwareSelected=false
        if let frame {
            guard let copy=command.makeBlitCommandEncoder() else { throw PreviewError("Could not copy decoded codec frame.") }
            copy.copy(from:frame.texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),
                      sourceSize:MTLSize(width:1280,height:720,depth:1),to:displayCache,destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin(x:0,y:0,z:0))
            copy.endEncoding()
            effect=displayCache; hardwareSelected=true
            status = .hardware(sequence:frame.sequence,age:sequence-frame.sequence)
        } else if let cachedSequence, sequence>=cachedSequence, sequence-cachedSequence<=2 {
            effect=displayCache; hardwareSelected=true
            status = .hardware(sequence:cachedSequence,age:sequence-cachedSequence)
        } else {
            try compute(command,state:fallback,source:canvas,destination:substitute)
            effect=substitute
            let failure=box?.tryFailure()?.localizedDescription
            status = .fallback(failure ?? submissionFailure ?? reason ?? (box == nil ? "Codec initialization in progress" : "No current decoded frame"))
        }
        guard let render=command.makeRenderCommandEncoder(descriptor:destination) else { throw PreviewError("Could not create codec presentation pass.") }
        render.setRenderPipelineState(present); render.setFragmentTexture(canvas,index:0); render.setFragmentTexture(effect,index:1)
        var constants=CodecPresentConstants(mode:mode == .fullscreen ? 1 : 2,hardware:hardwareSelected ? 1 : 0)
        render.setFragmentBytes(&constants,length:MemoryLayout<CodecPresentConstants>.stride,index:0)
        render.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3); render.endEncoding()
        if let frame, let box {
            var replaced=false
            if replaceLeases {
                // The previous output→cache blit is earlier in this same command
                // buffer. The mailbox retains that lease until all GPU use ends.
                try compute(command,state:scale,source:canvas,destination:codecInput)
                let submission=box.replace(frame,with:codecInput,commandBuffer:command,sequence:sequence)
                if submission.rawValue==0 { replaced=true; submissionFailure=nil; acceptedReplacements += 1 }
                else if submission.rawValue==1 { busyReplacements += 1 }
                else if submission.rawValue>=2 { submissionFailure="Codec replacement failed (status \(submission.rawValue))" }
            }
            if !replaced {
                guard box.releaseFrame(onCompletion:frame,commandBuffer:command) else { throw PreviewError("Could not register codec output lease completion.") }
            }
            leased=false; cachedSequence=frame.sequence
        } else if let box {
            try compute(command,state:scale,source:canvas,destination:codecInput)
            let submission=box.submitTexture(codecInput,commandBuffer:command,sequence:sequence)
            if submission.rawValue==0 { submissionFailure=nil }
            else if submission.rawValue>=2 { submissionFailure="Codec submission failed (status \(submission.rawValue))" }
        }
        return status
    }
}
