// Included inside OriginalOpaqueRenderer after the source shader ABI helper.
- (BOOL)sourceCityMotionEnabled{return _sourceCityMotionEnabled;}
- (NSString*)sourceCityMotionStatus{return _sourceCityMotionStatus ?: @"Off";}
- (NSUInteger)sourceCityMotionPackets{return _sourceCityMotionPackets;}
- (NSUInteger)sourceCityMotionRayOmissions{return _sourceCityMotionRayOmissions;}
- (BOOL)failCityMotionForTesting{return _failCityMotionForTesting;}
- (void)setFailCityMotionForTesting:(BOOL)fail{_failCityMotionForTesting=fail;}
- (void)setSourceCityMotionEnabled:(BOOL)enabled {
    _sourceCityMotionEnabled=enabled;_sourceCityMotionPackets=_sourceCityMotionRayOmissions=0;
    if(!enabled){_sourceCityMotionStatus=@"Off";return;}
    if(_cityMotion){_sourceCityMotionStatus=@"Ready: source vessel, buoy, wake and traffic meshes";return;}
    std::string why;_cityMotion=macfilm::citymotion::GpuScene::create(_device,why);
    _sourceCityMotionStatus=_cityMotion ? @"Ready: source vessel, buoy, wake and traffic meshes" : [NSString stringWithFormat:@"Fallback: source city motion unavailable (%s)",why.c_str()];
}
- (BOOL)encodeSourceCityMotion:(id<MTLRenderCommandEncoder>)encoder seconds:(float)seconds width:(NSUInteger)width height:(NSUInteger)height tensorField:(id<MTLTexture>)field error:(NSError**)error {
    _sourceCityMotionPackets=_sourceCityMotionRayOmissions=0;
    try {
        need(_sourceCityMotionEnabled && _cityMotion,"Source city motion is disabled or unavailable");
        need(_lastOpaqueSceneValid && seconds==_lastOpaqueSeconds && width==_lastOpaqueWidth && height==_lastOpaqueHeight,"Matching source city-motion Scene unavailable");
        if(field)need(field.device==_device && field.textureType==MTLTextureType2D && field.sampleCount==1 && (field.usage&MTLTextureUsageShaderRead),"Invalid source city-motion tensor");
        std::string why;macfilm::citymotion::Prepared prepared;const bool ready=_cityMotion->prepare(_lastMotionFrame,_lastMotionCamera,float(width)/height,prepared,why);need(ready,why.c_str());
        need(!_failCityMotionForTesting,"Injected failure before city-motion draw");
        if(prepared.packets.empty()){_sourceCityMotionStatus=@"Inactive: source city-motion cue or camera";return YES;}
        const auto scene=_lastOpaqueScene;
        [encoder setRenderPipelineState:_pipeline];[encoder setDepthStencilState:_depth];[encoder setCullMode:MTLCullModeNone];[encoder setFrontFacingWinding:MTLWindingClockwise];
        [encoder setVertexBytes:&scene length:sizeof(scene) atIndex:[self slot:@"VSMain" name:@"Scene" kind:@"buffer"]];[encoder setFragmentBytes:&scene length:sizeof(scene) atIndex:[self slot:@"PSMain" name:@"Scene" kind:@"buffer"]];
        NSDictionary* fb=@{@"verified":_counter,@"gCityLights":(_practicalLights.lights ?: _dummy),@"gCityLightCells":(_practicalLights.cells ?: _dummy)};
        for(NSString* n in fb)if(_bindings[@"PSMain"][n])[encoder setFragmentBuffer:fb[n] offset:0 atIndex:[self slot:@"PSMain" name:n kind:@"buffer"]];
        for(NSString* n in _textures)if(_bindings[@"PSMain"][n])[encoder setFragmentTexture:(field&&[n isEqual:@"tensorField"])?field:_textures[n] atIndex:[self slot:@"PSMain" name:n kind:@"texture"]];
        for(NSString* n in _samplers)if(_bindings[@"PSMain"][n])[encoder setFragmentSamplerState:_samplers[n] atIndex:[self slot:@"PSMain" name:n kind:@"sampler"]];
        [encoder setVertexBuffer:prepared.instances offset:0 atIndex:[self slot:@"VSMain" name:@"sceneInstances" kind:@"buffer"]];
        const auto kit=macfilm::taipeiPlacement(seconds);
        for(uint32_t i=0;i<prepared.packets.size();++i){const auto& p=prepared.packets[i];const auto& g=_cityMotion->mesh(p.mesh);const auto& sub=_cityMotion->source().meshes()[p.mesh].submeshes[p.submesh];
            [encoder setVertexBuffer:g.vertices offset:0 atIndex:[self slot:@"VSMain" name:@"vertices" kind:@"buffer"]];[encoder setVertexBuffer:g.indices offset:0 atIndex:[self slot:@"VSMain" name:@"indices" kind:@"buffer"]];[encoder setVertexBuffer:g.first offset:0 atIndex:[self slot:@"VSMain" name:@"meshFirstIndices" kind:@"buffer"]];
            Draw d{{kit.x,kit.y,kit.z,.08f/kit.scale},i};[encoder setVertexBytes:&d length:sizeof(d) atIndex:[self slot:@"VSMain" name:@"Draw" kind:@"buffer"]];[encoder setFragmentBytes:&d length:sizeof(d) atIndex:[self slot:@"PSMain" name:@"Draw" kind:@"buffer"]];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:sub.indexCount];
        }
        _sourceCityMotionPackets=prepared.packets.size();_sourceCityMotionRayOmissions=std::count_if(prepared.packets.begin(),prepared.packets.end(),[](const auto& p){return !p.rasterOnly;});
        _sourceCityMotionStatus=[NSString stringWithFormat:@"Encoded: %zu source vessel, buoy, wake and traffic packets; %zu solid packets absent from ray scene; GPU completion not separately tracked",prepared.packets.size(),(size_t)_sourceCityMotionRayOmissions];return YES;
    }catch(const std::exception& ex){
        _sourceCityMotionStatus=[NSString stringWithFormat:@"Fallback: source city motion unavailable (%s)",ex.what()];
        if(error)*error=[NSError errorWithDomain:@"OriginalCityMotion" code:1 userInfo:@{NSLocalizedDescriptionKey:_sourceCityMotionStatus}];return NO;
    }
}
