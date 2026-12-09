// Included inside OriginalOpaqueRenderer's Objective-C++ implementation.
// The source renderer remains the fallback until an exact lease is available.
- (BOOL)encodeCityCached:(id<MTLRenderCommandEncoder>)encoder command:(id<MTLCommandBuffer>)command seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(id<MTLTexture>)field liveScene:(const FilmLiveSceneResult*)live sharedCamera:(const FilmSharedCameraSnapshot*)shared error:(NSError **)error {
    bool validated=false;
    try {
        need(shared&&command,"Exact city cache needs a validated camera and command buffer");validateLive(live,shared,seconds,width,height);validated=true;
        if(!_cityCache && _cityCacheFailure.empty())_cityCache=macfilm::citycache::ExactCityController::create(_device,_catalog,_cityCacheFailure);
        if(_cityCache){
            boo::FrameContext frame{};frame.samplePosition=int64_t(live->frame);frame.motionScale=1;auto camera=macfilm::shared::camera(*shared);
            applyLive(*live,frame,camera);camera=macfilm::shared::camera(*shared);frame.seeking=live->seeking;
            macfilm::citycache::ExactCityRequest request;request.frame=frame;request.camera=camera;request.width=(uint32_t)width;request.height=(uint32_t)height;request.timeline=shared->timeline;request.editionToken=shared->editionToken;request.timingValid=true;
            const auto ready=_cityCache->step(request);
            if(ready.state==macfilm::citycache::ExactCityState::Ready&&ready.lease){
                if(field)need(field.device==_device && field.textureType==MTLTextureType2D && field.sampleCount==1 && (field.usage&MTLTextureUsageShaderRead),"Invalid cached city tensor texture");
                Scene scene{};std::memcpy(&scene,live->scene.bytes,sizeof(scene));const float t=float(double(frame.samplePosition)/frame.sampleRate);
                const uint32_t expectedKit=(t>=245.f&&t<275.f)?1u:2u;need(scene.act==expectedKit,"Cached city scene route mismatch");
                [self applySourceWetness:&scene];[self applySourcePractical:&scene];
                [encoder setRenderPipelineState:_pipeline];[encoder setDepthStencilState:_depth];[encoder setCullMode:MTLCullModeNone];[encoder setFrontFacingWinding:MTLWindingClockwise];
                [encoder setVertexBytes:&scene length:sizeof(scene) atIndex:[self slot:@"VSMain" name:@"Scene" kind:@"buffer"]];[encoder setFragmentBytes:&scene length:sizeof(scene) atIndex:[self slot:@"PSMain" name:@"Scene" kind:@"buffer"]];
                NSDictionary* fb=@{@"verified":_counter,@"gCityLights":(_practicalLights.lights ?: _dummy),@"gCityLightCells":(_practicalLights.cells ?: _dummy)};
                for(NSString* n in fb)if(_bindings[@"PSMain"][n])[encoder setFragmentBuffer:fb[n] offset:0 atIndex:[self slot:@"PSMain" name:n kind:@"buffer"]];
                for(NSString* n in _textures)if(_bindings[@"PSMain"][n])[encoder setFragmentTexture:(field&&[n isEqual:@"tensorField"])?field:_textures[n] atIndex:[self slot:@"PSMain" name:n kind:@"texture"]];
                for(NSString* n in _samplers)if(_bindings[@"PSMain"][n])[encoder setFragmentSamplerState:_samplers[n] atIndex:[self slot:@"PSMain" name:n kind:@"sampler"]];
                macfilm::citycache::MetalCitySlots slots{[self slot:@"VSMain" name:@"vertices" kind:@"buffer"],[self slot:@"VSMain" name:@"indices" kind:@"buffer"],[self slot:@"VSMain" name:@"sceneInstances" kind:@"buffer"],[self slot:@"VSMain" name:@"meshFirstIndices" kind:@"buffer"],[self slot:@"VSMain" name:@"Draw" kind:@"buffer"],[self slot:@"PSMain" name:@"Draw" kind:@"buffer"]};
                const auto kit=macfilm::taipeiPlacement(seconds);std::array<float,4> kitData{kit.x,kit.y,kit.z,.08f/kit.scale};std::string why;
                if(ready.lease->encode(command,encoder,slots,kitData,why)){
                    _cityPacketCount=ready.lease->instanceCount();_cityBatchCount=ready.lease->batchCount();_citySkippedGlassCount=ready.lease->skippedGlass();_citySkippedCutoutCount=ready.lease->skippedCutout();
                    _cityCacheStatus=@"Encoded: exact cached city; GPU completion not separately tracked";return YES;
                }
                _cityCacheStatus=[NSString stringWithFormat:@"Fallback: cached city encode failed (%s)",why.c_str()];
            }else _cityCacheStatus=[NSString stringWithFormat:@"Fallback: exact city cache %s; source city retained; recent proof disabled",ready.reason.c_str()];
        }else _cityCacheStatus=[NSString stringWithFormat:@"Fallback: city cache unavailable (%s)",_cityCacheFailure.c_str()];
        _liveScene=*live;_liveSceneValid=true;
        const BOOL ok=[self encodeCity:encoder seconds:seconds width:width height:height tensorField:field error:error];_liveSceneValid=false;return ok;
    }catch(const std::exception& ex){
        _cityCacheStatus=[NSString stringWithFormat:@"Fallback: cached city failed (%s); source city retained",ex.what()];
        if(validated){_liveScene=*live;_liveSceneValid=true;const BOOL ok=[self encodeCity:encoder seconds:seconds width:width height:height tensorField:field error:error];_liveSceneValid=false;return ok;}
        if(_cityCache)_cityCache->reset();
        if(error)*error=[NSError errorWithDomain:@"OriginalCachedCity" code:1 userInfo:@{NSLocalizedDescriptionKey:@(ex.what())}];return NO;
    }
}
