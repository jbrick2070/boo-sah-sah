import Foundation
import Metal

/// Private same-frame split ray targets. The producer must use equal depth, clear
/// all guides, mark uncovered mod/viewZ far, and write alpha one for drawn pixels.
struct RaySplitTargets {
    let base: MTLTexture
    let guides: SpatialGuides
}

enum SourceRayFilter {
    case raw, spatial
    // Use only on an explicitly held scene, with sample seed matching priorSamples.
    case held(HistoryIdentity, UInt32)
}

final class SourceRayResolve {
    private let queue: MTLCommandQueue
    private let filter: SourceHistory
    private let composite: MTLRenderPipelineState
    private var targets: RaySplitTargets?
    private var last: MTLCommandBuffer?
    init(queue: MTLCommandQueue, library: MTLLibrary) throws {
        self.queue=queue;filter=try SourceHistory(queue:queue,library:library)
        let desc=MTLRenderPipelineDescriptor()
        desc.vertexFunction=library.makeFunction(name:"VSAccum");desc.fragmentFunction=library.makeFunction(name:"PSAccumResolve")
        let a=desc.colorAttachments[0]!;a.pixelFormat = .rgba16Float
        // Original sources write alpha=1 per covered sample; staged background clears to alpha=0.
        a.isBlendingEnabled=true;a.rgbBlendOperation = .add;a.alphaBlendOperation = .add
        a.sourceRGBBlendFactor = .sourceAlpha;a.destinationRGBBlendFactor = .oneMinusSourceAlpha
        a.sourceAlphaBlendFactor = .one;a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        composite=try queue.device.makeRenderPipelineState(descriptor:desc)
    }
    func invalidate() { filter.invalidate() }
    func priorSamples(_ key:HistoryIdentity,width:Int,height:Int)throws->UInt32 {
        try filter.priorSamples(identity:key,width:width,height:height)
    }
    func discardUncommitted(_ command:MTLCommandBuffer) {
        if last === command && command.status == .notEnqueued {
            filter.discardUncommitted(command);filter.invalidate();targets=nil;last=nil
        }
    }
    private func makeTargets(width:Int,height:Int)throws->RaySplitTargets {
        func make(_ format:MTLPixelFormat)throws->MTLTexture {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
            d.storageMode = .private;d.usage=[.shaderRead,.renderTarget]
            guard let t=queue.device.makeTexture(descriptor:d) else {throw HistoryError("Cannot allocate source ray split textures")}
            return t
        }
        return try RaySplitTargets(base:make(.rgba16Float),guides:SpatialGuides(normalRoughness:make(.rgba16Float),diffuse:make(.rgba16Float),specular:make(.rgba16Float),modulationDepth:make(.rgba32Uint)))
    }
    // No wait; no public target write until every private encoder has succeeded.
    @discardableResult func encode(_ cmd:MTLCommandBuffer,into hdr:MTLTexture,mode:SourceRayFilter,
                                  produce:(RaySplitTargets)throws->Bool)throws->Bool {
        guard cmd.retainedReferences,cmd.commandQueue === queue,cmd.status == .notEnqueued,hdr.device === queue.device,hdr.textureType == .type2D,
              hdr.sampleCount==1,hdr.pixelFormat == .rgba16Float,hdr.usage.contains(.renderTarget),hdr.storageMode != .memoryless
        else {throw HistoryError("Invalid original ray resolve target/command")}
        if let previous=last {
            switch previous.status {
            case .completed: break
            case .error: invalidate()
            default: throw HistoryError("Split ray resources in flight")
            }
        }
        let w=hdr.width,h=hdr.height
        let scale:Float,clamp:Bool
        switch mode {
        case .raw: invalidate();scale=0;clamp=false
        case .spatial: invalidate();scale=1;clamp=true
        case let .held(key,n):
            guard try priorSamples(key,width:w,height:h)==n else {throw HistoryError("Stale held-image source sample")}
            scale=1/(1+0.35*Float(n));clamp=false
        }
        if targets?.base.width != w || targets?.base.height != h { targets=try makeTargets(width:w,height:h) }
        guard let t=targets else {throw HistoryError("Source ray targets unavailable")}
        // Even when the producer fails after encoding, the private textures remain
        // tied to this command. Preserve the caller's previously rendered scene.
        last=cmd
        do {
            guard try produce(t) else {return false}
            try filter.resolveSpatial(cmd,hdr:t.base,guides:t.guides,scale:scale,centerClamp:clamp)
            if case let .held(key,_) = mode {try filter.accumulate(cmd,hdr:t.base,identity:key)}
            let p=MTLRenderPassDescriptor();let a=p.colorAttachments[0]!
            a.texture=hdr;a.loadAction = .load;a.storeAction = .store
            guard let e=cmd.makeRenderCommandEncoder(descriptor:p) else {throw HistoryError("No split ray replacement encoder")}
            e.label="Copy resolved source rays on covered pixels";e.setRenderPipelineState(composite)
            e.setFragmentTexture(t.base,index:0);e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3);e.endEncoding()
            return true
        } catch { filter.invalidate();throw error }
    }
}
