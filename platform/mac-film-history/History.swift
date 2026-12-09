import Foundation
import Metal

struct HistoryError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description=text }
}

// Identity of a stationary film image. Revisions must cover camera/projection,
// animated and static geometry, materials, lights and sample-independent shader
// constants. Do not change them for the intentional path seed or subpixel jitter.
struct HistoryIdentity: Equatable {
    let timeline: UInt64, filmSample: Int64, viewRevision: UInt64, sceneRevision: UInt64, mode: UInt32
}
struct SpatialGuides {
    let normalRoughness, diffuse, specular, modulationDepth: MTLTexture
}
struct HistoryStep { let samples: UInt32, reset: Bool }

// Single render owner and queue. No GPU waits. Keep the caller's HDR fallback on
// busy/invalid input. Successful encode requires committing the supplied command.
final class SourceHistory {
    private let queue: MTLCommandQueue
    private let spatialPS, blendPS, resolvePS: MTLRenderPipelineState
    private(set) var history: MTLTexture?
    private var last: MTLCommandBuffer?, key: HistoryIdentity?, count: UInt32=0
    init(queue: MTLCommandQueue, library: MTLLibrary) throws {
        self.queue=queue
        func make(_ fs:String,_ format:MTLPixelFormat,_ mode:Int) throws -> MTLRenderPipelineState {
            let p=MTLRenderPipelineDescriptor()
            guard let vs=library.makeFunction(name:"VSAccum"),let f=library.makeFunction(name:fs) else { throw HistoryError("Missing original stage "+fs) }
            p.vertexFunction=vs;p.fragmentFunction=f
            let a=p.colorAttachments[0]!;a.pixelFormat=format
            if mode != 0 {
                a.isBlendingEnabled=true;a.rgbBlendOperation = .add;a.alphaBlendOperation = .add
                a.sourceRGBBlendFactor=mode==1 ? .one : .blendColor
                a.destinationRGBBlendFactor=mode==1 ? .one : .oneMinusBlendColor
                a.sourceAlphaBlendFactor=mode==1 ? .zero : .blendAlpha
                a.destinationAlphaBlendFactor=mode==1 ? .one : .oneMinusBlendAlpha
            }
            return try queue.device.makeRenderPipelineState(descriptor:p)
        }
        spatialPS=try make("PSDeterministicResolve",.rgba16Float,1)
        blendPS=try make("PSAccumBlend",.rgba32Float,2)
        resolvePS=try make("PSAccumResolve",.rgba16Float,0)
    }
    func invalidate() { key=nil;count=0 } // Preserve in-flight GPU ownership.
    // Call only when the owning renderer discards this uncommitted command.
    // Detach its private target even if the command retains its encoded resources.
    func discardUncommitted(_ cmd: MTLCommandBuffer) {
        if last === cmd && cmd.status == .notEnqueued { last=nil;history=nil;invalidate() }
    }
    private func command(_ c: MTLCommandBuffer)throws {
        guard c.commandQueue === queue, c.status == .notEnqueued else {throw HistoryError("Need an uncommitted command on the initialization queue")}
    }
    private func valid(_ t:MTLTexture,_ fmt:MTLPixelFormat,_ w:Int,_ h:Int,_ usage:MTLTextureUsage) -> Bool {
        t.device === queue.device && t.textureType == .type2D && t.sampleCount==1 && t.width==w && t.height==h && t.pixelFormat==fmt && t.storageMode != .memoryless && t.usage.contains(usage)
    }
    private func encoder(_ c:MTLCommandBuffer,_ t:MTLTexture,_ load:MTLLoadAction,_ ps:MTLRenderPipelineState)throws->MTLRenderCommandEncoder {
        let d=MTLRenderPassDescriptor();let a=d.colorAttachments[0]!
        a.texture=t;a.loadAction=load;a.storeAction = .store;a.clearColor=MTLClearColorMake(0,0,0,0)
        guard let e=c.makeRenderCommandEncoder(descriptor:d) else {throw HistoryError("Cannot create history render encoder")}
        e.setRenderPipelineState(ps);return e
    }
    // Input HDR must already contain the base color from the source split pass.
    func resolveSpatial(_ cmd:MTLCommandBuffer, hdr:MTLTexture, guides g:SpatialGuides,
                        scale:Float, centerClamp:Bool)throws {
        try command(cmd)
        let w=hdr.width,h=hdr.height,ts=[g.normalRoughness,g.diffuse,g.specular,g.modulationDepth]
        guard scale.isFinite && scale>=0 && scale<=1 && valid(hdr,.rgba16Float,w,h,.renderTarget),
              ts.enumerated().allSatisfy({ valid($1,$0==3 ? .rgba32Uint : .rgba16Float,w,h,.shaderRead) && $1 !== hdr }) else {throw HistoryError("Invalid split output guides or HDR")}
        let e=try encoder(cmd,hdr,.load,spatialPS)
        var words=SIMD4<UInt32>(UInt32(w),UInt32(h),scale.bitPattern,centerClamp ? 1 : 0)
        e.setFragmentBytes(&words,length:16,index:0)
        for (i,t) in ts.enumerated(){e.setFragmentTexture(t,index:i)}
        e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3);e.endEncoding()
    }
    static func weight(prior: UInt32)->Float { 1/Float(min(prior,4095)+1) }
    // Preserve new stochastic seeds beyond sample 4096. Only the blend weight is capped.
    static func nextSample(after prior:UInt32)->UInt32 { prior == .max ? .max : prior+1 }
    // Query before generating the path seed and spatial scale. Called on the same render owner.
    func priorSamples(identity:HistoryIdentity,width:Int,height:Int)throws->UInt32 {
        guard width>0 && height>0 && identity.filmSample>=0 && identity.mode<=3 else {throw HistoryError("Invalid accumulation plan")}
        if let pending=last {
            switch pending.status {
            case .completed:break
            case .error:invalidate()
            default:throw HistoryError("Previous history command still in flight")
            }
        }
        return history?.width==width && history?.height==height && key==identity ? count : 0
    }
    @discardableResult func accumulate(_ cmd:MTLCommandBuffer,hdr:MTLTexture,identity:HistoryIdentity)throws->HistoryStep {
        try command(cmd)
        guard identity.filmSample>=0 && identity.mode<=3 && valid(hdr,.rgba16Float,hdr.width,hdr.height,[.shaderRead,.renderTarget]) else { invalidate();throw HistoryError("Invalid accumulation source") }
        let prior=try priorSamples(identity:identity,width:hdr.width,height:hdr.height)
        let changedSize=history?.width != hdr.width || history?.height != hdr.height
        if changedSize {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba32Float,width:hdr.width,height:hdr.height,mipmapped:false)
            d.storageMode = .private;d.usage=[.renderTarget,.shaderRead]
            guard let t=queue.device.makeTexture(descriptor:d) else {invalidate();throw HistoryError("Cannot allocate RGBA32F history")}
            history=t
        }
        let reset=prior==0
        guard let hist=history else {throw HistoryError("No history")}
        let weight=Self.weight(prior:prior)
        let e=try encoder(cmd,hist,reset ? .clear : .load,blendPS)
        e.setBlendColor(red:weight,green:weight,blue:weight,alpha:weight);e.setFragmentTexture(hdr,index:0)
        e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3);e.endEncoding()
        // Once the history write has been encoded the command must retire before reuse,
        // including if a later encoder could not be created.
        last=cmd;invalidate()
        let r=try encoder(cmd,hdr,.dontCare,resolvePS);r.setFragmentTexture(hist,index:0)
        r.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3);r.endEncoding()
        key=identity;count=Self.nextSample(after:prior)
        return HistoryStep(samples:count,reset:reset)
    }
}
