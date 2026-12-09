#pragma once
#import <Metal/Metal.h>
#ifdef __cplusplus
extern "C" {
#endif
void BooProfBegin(id<MTLCommandBuffer> cb,NSString* path);
void BooProfEnd(id<MTLCommandBuffer> cb);
id<MTLRenderCommandEncoder> BooProfRender(id<MTLCommandBuffer> cb,MTLRenderPassDescriptor* pass,NSString* label);
id<MTLComputeCommandEncoder> BooProfCompute(id<MTLCommandBuffer> cb,NSString* label);
id<MTLBlitCommandEncoder> BooProfBlit(id<MTLCommandBuffer> cb,NSString* label);
id<MTLAccelerationStructureCommandEncoder> BooProfAS(id<MTLCommandBuffer> cb,NSString* label);

void BooProfRecipe(BOOL used,uint32_t flags);
BOOL BooProfUsedRecipe(void);
uint32_t BooProfFlags(void);
#ifdef __cplusplus
}
#endif
