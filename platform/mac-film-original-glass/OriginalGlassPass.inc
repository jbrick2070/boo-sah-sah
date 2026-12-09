// Included in the original renderer's Objective-C++ translation unit so existing
// graph and player targets get the same pass without duplicating asset resources.
#import "OriginalGlassPass.h"
@implementation BSSOriginalGlassPass {
    id<MTLTexture> _focus;
}
- (id<MTLTexture>)encodeCommand:(id<MTLCommandBuffer>)command sceneHDR:(id<MTLTexture>)hdr
                 sceneDistance:(id<MTLTexture>)dist hardwareDepth:(id<MTLTexture>)depth
                 snapshotColor:(id<MTLTexture>)colorCopy snapshotDistance:(id<MTLTexture>)distCopy
                          draw:(BOOL (^)(id<MTLRenderCommandEncoder>,NSError **))draw error:(NSError **)error {
    return [self encodeCommand:command sceneHDR:hdr sceneDistance:dist hardwareDepth:depth snapshotColor:colorCopy
        snapshotDistance:distCopy copyRegion:MTLRegionMake2D(0,0,hdr.width,hdr.height) draw:draw error:error];
}
- (id<MTLTexture>)encodeCommand:(id<MTLCommandBuffer>)command sceneHDR:(id<MTLTexture>)hdr
                 sceneDistance:(id<MTLTexture>)dist hardwareDepth:(id<MTLTexture>)depth
                 snapshotColor:(id<MTLTexture>)colorCopy snapshotDistance:(id<MTLTexture>)distCopy
                    copyRegion:(MTLRegion)region draw:(BOOL (^)(id<MTLRenderCommandEncoder>,NSError **))draw error:(NSError **)error {
    auto fail = [&](NSString *why)->id<MTLTexture>{
        if(error) *error=[NSError errorWithDomain:@"BSSOriginalGlassPass" code:1 userInfo:@{NSLocalizedDescriptionKey:why}];
        return nil;
    };
    auto d=command.device;
    if(!hdr || !dist || !depth || !colorCopy || !distCopy || !d || !draw ||
       hdr.pixelFormat!=MTLPixelFormatRGBA16Float || dist.pixelFormat!=MTLPixelFormatR32Float ||
       depth.pixelFormat!=MTLPixelFormatDepth32Float || colorCopy.pixelFormat!=hdr.pixelFormat ||
       distCopy.pixelFormat!=dist.pixelFormat || colorCopy==hdr || distCopy==dist)
        return fail(@"Invalid original glass target formats or aliased scene snapshot");
    for(id<MTLTexture> t in @[hdr,dist,depth,colorCopy,distCopy])
        if(t.width!=hdr.width || t.height!=hdr.height || t.sampleCount!=1 ||
           t.textureType!=MTLTextureType2D || t.device!=d) return fail(@"Original glass target size or device mismatch");
    if(region.origin.z!=0 || region.size.depth!=1 || !region.size.width || !region.size.height ||
       region.origin.x>=hdr.width || region.origin.y>=hdr.height || region.size.width>hdr.width-region.origin.x ||
       region.size.height>hdr.height-region.origin.y)return fail(@"Invalid original glass copy rectangle");
    if(!(colorCopy.usage&MTLTextureUsageShaderRead) || !(distCopy.usage&MTLTextureUsageShaderRead))
        return fail(@"Original glass snapshots must be shader-readable");
    for(id<MTLTexture> t in @[hdr,dist,depth])
        if(!(t.usage&MTLTextureUsageRenderTarget)) return fail(@"Original glass scene attachments must be renderable");
    if(!_focus || _focus.width!=hdr.width || _focus.height!=hdr.height || _focus.device!=d) {
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:hdr.width height:hdr.height mipmapped:NO];
        td.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;td.storageMode=MTLStorageModePrivate;
        auto next=[d newTextureWithDescriptor:td];if(!next)return fail(@"Could not allocate original glass focus distance");
        next.label=@"Original glass focus distance";_focus=next;
    }
    auto copy=[command blitCommandEncoder];if(!copy)return fail(@"Could not encode original glass snapshots");
    copy.label=@"Original glass snapshots";
    auto copyBase=[&](id<MTLTexture> src,id<MTLTexture> dst,MTLRegion b){
        [copy copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:b.origin sourceSize:b.size
                    toTexture:dst destinationSlice:0 destinationLevel:0 destinationOrigin:b.origin];
    };
    copyBase(hdr,colorCopy,region);copyBase(dist,distCopy,region);copyBase(dist,_focus,MTLRegionMake2D(0,0,hdr.width,hdr.height));[copy endEncoding];
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=hdr;pass.colorAttachments[1].texture=dist;pass.colorAttachments[7].texture=_focus;
    for(int j:{0,1,7}){pass.colorAttachments[j].loadAction=MTLLoadActionLoad;pass.colorAttachments[j].storeAction=MTLStoreActionStore;}
    pass.depthAttachment.texture=depth;pass.depthAttachment.loadAction=MTLLoadActionLoad;pass.depthAttachment.storeAction=MTLStoreActionStore;
    auto enc=[command renderCommandEncoderWithDescriptor:pass];if(!enc)return fail(@"Could not encode original refractive glass pass");
    enc.label=@"Original raster glass";BOOL ok=draw(enc,error);[enc endEncoding];
    return ok?_focus:nil;
}
@end
