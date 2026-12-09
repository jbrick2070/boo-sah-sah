#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
// Opt-in authored opaque overlay. Glass and cutouts remain in the fallback.
@interface OriginalOpaqueRenderer : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device assetRoot:(NSURL *)assetRoot shaderDirectory:(NSURL *)shaderDirectory error:(NSError **)error;
+ (BOOL)supportsSeconds:(float)seconds;
@property(nonatomic,readonly) NSUInteger opaquePacketCount, skippedGlassCount, skippedCutoutCount, unresolvedCount;
// Retains the original 105-second cross-device fixture only.
- (BOOL)encodeOrchidDiagnostic:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error;
- (BOOL)encode:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
