#import "FilmCodec.h"
#import <CoreVideo/CoreVideo.h>
#import <CoreMedia/CoreMedia.h>
#import <VideoToolbox/VideoToolbox.h>
#include <chrono>
#include <mutex>
#include <atomic>

namespace {
constexpr int W=1280,H=720;
struct Callbacks {
    std::mutex lock;
    CMSampleBufferRef sample=nullptr;
    CVPixelBufferRef decoded=nullptr;
    OSStatus encodeStatus=noErr, decodeStatus=noErr;
    CMTime decodedPTS=kCMTimeInvalid;
    bool encodeDropped=false, decodeDropped=false;
    ~Callbacks() { if(sample) CFRelease(sample); if(decoded) CFRelease(decoded); }
};
void onEncode(void* ctx,void*,OSStatus status,VTEncodeInfoFlags flags,CMSampleBufferRef sample) {
    auto& c=*static_cast<Callbacks*>(ctx); std::lock_guard<std::mutex> guard(c.lock);
    c.encodeStatus=status; c.encodeDropped=(flags&kVTEncodeInfo_FrameDropped)!=0;
    if(sample && CMSampleBufferDataIsReady(sample)) { if(c.sample) CFRelease(c.sample); c.sample=(CMSampleBufferRef)CFRetain(sample); }
}
void onDecode(void* ctx,void*,OSStatus status,VTDecodeInfoFlags flags,CVImageBufferRef image,CMTime pts,CMTime) {
    auto& c=*static_cast<Callbacks*>(ctx); std::lock_guard<std::mutex> guard(c.lock);
    c.decodeStatus=status; c.decodeDropped=(flags&kVTDecodeInfo_FrameDropped)!=0; c.decodedPTS=pts;
    if(image) { if(c.decoded) CFRelease(c.decoded); c.decoded=(CVPixelBufferRef)CFRetain(image); }
}
bool isHardware(VTSessionRef session,CFStringRef key) {
    CFTypeRef value=nullptr; OSStatus status=VTSessionCopyProperty(session,key,kCFAllocatorDefault,&value);
    bool yes=status==noErr && value && CFGetTypeID(value)==CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    if(value) CFRelease(value); return yes;
}
NSError* problem(NSString* label,NSInteger code) {
    return [NSError errorWithDomain:@"BooFilmCodec" code:code userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"%@ (code %ld)",label,(long)code]}];
}
}
@implementation FilmCodec {
    id<MTLDevice> _device; id<MTLCommandQueue> _queue;
    id<MTLComputePipelineState> _pack, _unpack;
    id<MTLTexture> _result;
    CVMetalTextureCacheRef _cache; CVPixelBufferRef _input;
    VTCompressionSessionRef _encoder; VTDecompressionSessionRef _decoder;
    Callbacks* _callbacks; NSLock* _busy;
    BOOL _encHardware; std::atomic<bool> _decHardware; uint64_t _frame;
    std::atomic<double> _lastMs;
    bool _faulted;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library error:(NSError**)error {
    if(!(self=[super init])) return nil;
    _decHardware.store(false); _lastMs.store(0);
    _device=device; _busy=[NSLock new]; _callbacks=new Callbacks;
    _queue=[device newCommandQueue];
    id<MTLFunction> pack=[library newFunctionWithName:@"pack709"], unpack=[library newFunctionWithName:@"unpack709"];
    if(!device || !_queue || !pack || !unpack) { if(error) *error=problem(@"Metal codec kernels unavailable",-1); return nil; }
    _pack=[device newComputePipelineStateWithFunction:pack error:error];
    _unpack=[device newComputePipelineStateWithFunction:unpack error:error];
    if(!_pack || !_unpack) return nil;
    NSDictionary* textureAttrs=@{(__bridge NSString*)kCVMetalTextureUsage:@(MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite)};
    CVReturn cv=CVMetalTextureCacheCreate(kCFAllocatorDefault,nullptr,device,(__bridge CFDictionaryRef)textureAttrs,&_cache);
    if(cv!=kCVReturnSuccess) { if(error) *error=problem(@"Metal texture cache creation failed",cv); return nil; }
    NSDictionary* pbAttrs=@{(__bridge NSString*)kCVPixelBufferMetalCompatibilityKey:@YES,(__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey:@{}};
    cv=CVPixelBufferCreate(kCFAllocatorDefault,W,H,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,(__bridge CFDictionaryRef)pbAttrs,&_input);
    if(cv!=kCVReturnSuccess) { if(error) *error=problem(@"NV12 input allocation failed",cv); return nil; }
    CVBufferSetAttachment(_input,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_709_2,kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(_input,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_709_2,kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(_input,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_ITU_R_709_2,kCVAttachmentMode_ShouldPropagate);
    MTLTextureDescriptor* d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite; d.storageMode=MTLStorageModeShared;
    _result=[device newTextureWithDescriptor:d];
    if(!_result) { if(error) *error=problem(@"Output texture allocation failed",-1); return nil; }
    NSDictionary* spec=@{(__bridge NSString*)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder:@YES};
    OSStatus st=VTCompressionSessionCreate(kCFAllocatorDefault,W,H,kCMVideoCodecType_H264,(__bridge CFDictionaryRef)spec,nullptr,nullptr,onEncode,_callbacks,&_encoder);
    if(st!=noErr) { if(error) *error=problem(@"Hardware encoder unavailable",st); return nil; }
    NSArray* settings=@[@[(__bridge NSString*)kVTCompressionPropertyKey_AverageBitRate,@950000],
        @[(__bridge NSString*)kVTCompressionPropertyKey_ExpectedFrameRate,@60],
        @[(__bridge NSString*)kVTCompressionPropertyKey_MaxKeyFrameInterval,@30],
        @[(__bridge NSString*)kVTCompressionPropertyKey_RealTime,@YES],
        @[(__bridge NSString*)kVTCompressionPropertyKey_AllowFrameReordering,@NO],
        @[(__bridge NSString*)kVTCompressionPropertyKey_ProfileLevel,(__bridge NSString*)kVTProfileLevel_H264_Baseline_AutoLevel]];
    for(NSArray* setting in settings) {
        st=VTSessionSetProperty(_encoder,(__bridge CFStringRef)setting[0],(__bridge CFTypeRef)setting[1]);
        if(st!=noErr) { if(error) *error=problem([NSString stringWithFormat:@"Encoder configuration failed: %@",setting[0]],st); return nil; }
    }
    st=VTCompressionSessionPrepareToEncodeFrames(_encoder); _encHardware=isHardware(_encoder,kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder);
    if(st!=noErr || !_encHardware) { if(error) *error=problem(@"Hardware encoder not verified",st); return nil; }
    return self;
}
- (void)dealloc {
    if(_encoder) { VTCompressionSessionInvalidate(_encoder); CFRelease(_encoder); }
    if(_decoder) { VTDecompressionSessionInvalidate(_decoder); CFRelease(_decoder); }
    if(_input) CFRelease(_input); if(_cache) CFRelease(_cache); delete _callbacks;
}
- (BOOL)encoderHardwareVerified { return _encHardware; }
- (BOOL)decoderHardwareVerified { return _decHardware.load(); }
- (double)lastRoundTripMilliseconds { return _lastMs.load(); }
- (BOOL)encodePlanes:(CVPixelBufferRef)buffer command:(id<MTLCommandBuffer>)command state:(id<MTLComputePipelineState>)state input:(id<MTLTexture>)rgb output:(BOOL)output error:(NSError**)error {
    if(CVPixelBufferGetPixelFormatType(buffer)!=kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || CVPixelBufferGetWidth(buffer)!=W || CVPixelBufferGetHeight(buffer)!=H) { if(error) *error=problem(@"Unexpected NV12 decoder output",-1); return NO; }
    CVMetalTextureRef y=nullptr, uv=nullptr;
    CVReturn r=CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault,_cache,buffer,nullptr,MTLPixelFormatR8Unorm,W,H,0,&y);
    if(r==kCVReturnSuccess) r=CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault,_cache,buffer,nullptr,MTLPixelFormatRG8Unorm,W/2,H/2,1,&uv);
    if(r!=kCVReturnSuccess || !y || !uv) { if(y) CFRelease(y); if(uv) CFRelease(uv); if(error) *error=problem(@"NV12 Metal plane mapping failed",r); return NO; }
    id<MTLComputeCommandEncoder> e=[command computeCommandEncoder];
    if(!e) { CFRelease(y); CFRelease(uv); if(error) *error=problem(@"Metal compute encoder unavailable",-1); return NO; }
    [e setComputePipelineState:state];
    [e setTexture:output?CVMetalTextureGetTexture(y):rgb atIndex:0];
    [e setTexture:output?CVMetalTextureGetTexture(uv):CVMetalTextureGetTexture(y) atIndex:1];
    [e setTexture:output?rgb:CVMetalTextureGetTexture(uv) atIndex:2];
    MTLSize grid=output?MTLSizeMake(W,H,1):MTLSizeMake(W/2,H/2,1);
    [e dispatchThreads:grid threadsPerThreadgroup:MTLSizeMake(16,8,1)]; [e endEncoding];
    // Hold Core Video texture wrappers until GPU completion.
    [command addCompletedHandler:^(id<MTLCommandBuffer>) { CFRelease(y); CFRelease(uv); }];
    return YES;
}
- (id<MTLTexture>)processCompletedTexture:(id<MTLTexture>)input error:(NSError**)error {
    if(![_busy tryLock]) { if(error) *error=problem(@"Codec busy; use clean input",-2); return nil; }
    id<MTLTexture> result=nil;
    CMSampleBufferRef sample=nullptr; CVPixelBufferRef decoded=nullptr;
    @try {
        auto start=std::chrono::steady_clock::now();
        if(_faulted) { if(error) *error=problem(@"Codec session faulted; recreate it and use the fallback",-3); return nil; }
        if(!input || input.device!=_device || (input.pixelFormat!=MTLPixelFormatBGRA8Unorm && input.pixelFormat!=MTLPixelFormatRGBA8Unorm)) { if(error) *error=problem(@"Expected completed BGRA8 or RGBA8 texture on the same device",-1); return nil; }
        { std::lock_guard<std::mutex> guard(_callbacks->lock); if(_callbacks->sample) { CFRelease(_callbacks->sample); _callbacks->sample=nullptr; } if(_callbacks->decoded) { CFRelease(_callbacks->decoded); _callbacks->decoded=nullptr; } _callbacks->encodeStatus=_callbacks->decodeStatus=noErr; _callbacks->encodeDropped=_callbacks->decodeDropped=false; _callbacks->decodedPTS=kCMTimeInvalid; }
        id<MTLCommandBuffer> pack=[_queue commandBuffer];
        if(!pack || ![self encodePlanes:_input command:pack state:_pack input:input output:NO error:error]) return nil;
        [pack commit]; [pack waitUntilCompleted];
        if(pack.status!=MTLCommandBufferStatusCompleted) { if(error) *error=pack.error?:problem(@"GPU conversion failed",-1); return nil; }
        CMTime expected=CMTimeMake(_frame++,60);
        OSStatus st=VTCompressionSessionEncodeFrame(_encoder,_input,expected,CMTimeMake(1,60),nullptr,nullptr,nullptr);
        if(st==noErr) st=VTCompressionSessionCompleteFrames(_encoder,kCMTimeInvalid);
        { std::lock_guard<std::mutex> guard(_callbacks->lock);
          if(st==noErr && _callbacks->encodeStatus==noErr && !_callbacks->encodeDropped && _callbacks->sample) sample=(CMSampleBufferRef)CFRetain(_callbacks->sample);
          else if(st==noErr) st=_callbacks->encodeStatus; }
        if(!sample || CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(sample),expected)!=0) { _faulted=true; if(error) *error=problem(@"H.264 encoding failed, dropped, or returned the wrong frame",st?:-3); return nil; }
        if(!_decoder) {
            CMFormatDescriptionRef fmt=CMSampleBufferGetFormatDescription(sample);
            NSDictionary* spec=@{(__bridge NSString*)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder:@YES};
            NSDictionary* attrs=@{(__bridge NSString*)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),(__bridge NSString*)kCVPixelBufferMetalCompatibilityKey:@YES,(__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey:@{}};
            VTDecompressionOutputCallbackRecord cb{onDecode,_callbacks};
            st=VTDecompressionSessionCreate(kCFAllocatorDefault,fmt,(__bridge CFDictionaryRef)spec,(__bridge CFDictionaryRef)attrs,&cb,&_decoder);
            if(st==noErr) _decHardware.store(isHardware(_decoder,kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder));
            if(st!=noErr || !_decHardware.load()) {
                if(_decoder) { VTDecompressionSessionInvalidate(_decoder); CFRelease(_decoder); _decoder=nullptr; }
                _faulted=true;
                if(error) *error=problem(@"Hardware decoder not verified",st?:-3); return nil;
            }
        }
        st=VTDecompressionSessionDecodeFrame(_decoder,sample,0,nullptr,nullptr);
        if(st==noErr) st=VTDecompressionSessionWaitForAsynchronousFrames(_decoder);
        { std::lock_guard<std::mutex> guard(_callbacks->lock);
          if(st==noErr && _callbacks->decodeStatus==noErr && !_callbacks->decodeDropped && _callbacks->decoded && CMTimeCompare(_callbacks->decodedPTS,expected)==0) decoded=(CVPixelBufferRef)CFRetain(_callbacks->decoded);
          else if(st==noErr) st=_callbacks->decodeStatus; }
        if(!decoded) { _faulted=true; if(error) *error=problem(@"H.264 decoding failed, dropped, or returned the wrong frame",st?:-3); return nil; }
        id<MTLCommandBuffer> unpack=[_queue commandBuffer];
        if(!unpack || ![self encodePlanes:decoded command:unpack state:_unpack input:_result output:YES error:error]) return nil;
        [unpack commit]; [unpack waitUntilCompleted];
        if(unpack.status!=MTLCommandBufferStatusCompleted) { if(error) *error=unpack.error?:problem(@"GPU reconstruction failed",-1); return nil; }
        _lastMs.store(std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count()); result=_result;
    } @finally { if(sample) CFRelease(sample); if(decoded) CFRelease(decoded); [_busy unlock]; }
    return result;
}
@end
