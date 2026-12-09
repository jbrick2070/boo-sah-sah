        {
            auto ml=lib(std::getenv("BOO_NATIVE_PROBE"));auto fn=[ml newFunctionWithName:@"nativeAlpha"];
            auto a=[fn newArgumentEncoderWithBufferIndex:0];
            auto pd=[MTLComputePipelineDescriptor new];pd.computeFunction=[ml newFunctionWithName:@"checkNative"];
            auto l=[MTLLinkedFunctions new];l.functions=@[fn];pd.linkedFunctions=l;pd.maxCallStackDepth=2;
            auto pso=[d newComputePipelineStateWithDescriptor:pd options:MTLPipelineOptionNone reflection:nil error:&e];
            check(pso,e.localizedDescription.UTF8String);auto fd=[MTLIntersectionFunctionTableDescriptor new];fd.functionCount=1;
            auto table=[pso newIntersectionFunctionTableWithDescriptor:fd];auto fh=[pso functionHandleWithFunction:fn];check(fh&&table&&a,"No test function table");
            [table setFunction:fh atIndex:0];auto ab=[d newBufferWithLength:a.encodedLength options:MTLResourceStorageModeShared];
            [a setArgumentBuffer:ab offset:0];[a setBuffer:inst offset:0 atIndex:0];[a setBuffer:first offset:0 atIndex:1];
            [a setBuffer:verts offset:0 atIndex:2];[a setBuffer:idx offset:0 atIndex:3];[a setTexture:alpha atIndex:4];[a setSamplerState:sampler atIndex:5];
            [table setBuffer:ab offset:0 atIndex:0];auto result=[d newBufferWithLength:count*8 options:MTLResourceStorageModeShared];
            auto cb=[q commandBuffer];auto en=[cb computeCommandEncoder];[en setComputePipelineState:pso];
            for(id<MTLResource>resource in @[blas,ab,inst,first,verts,idx,alpha])[en useResource:resource usage:MTLResourceUsageRead];
            [en setBuffer:rays offset:0 atIndex:0];[en setBuffer:result offset:0 atIndex:1];
            [en setAccelerationStructure:tlas atBufferIndex:2];[en setIntersectionFunctionTable:table atBufferIndex:3];
            [en dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];[en endEncoding];[cb commit];[cb waitUntilCompleted];
            check(cb.status==MTLCommandBufferStatusCompleted,cb.error.localizedDescription.UTF8String);
            std::ofstream outFile(root/("native-"+std::to_string(mask)+".bin"),std::ios::binary);outFile.write((char*)result.contents,count*8);check(bool(outFile),"Native output write");
        }
