        const char* exportDir=getenv("BOO_PROFILE_PACKET");
        const bool exporting=exportDir && demand.frame.samplePosition==154ll*48000 && scene.width==640 && split;
        if(exporting){
            std::filesystem::path dir(exportDir);
            writeData(dir/"scene.bin",&scene,sizeof scene);float packetKit[]={kit.x,kit.y,kit.z,.08f/kit.scale};writeData(dir/"kit.bin",packetKit,16);
            auto dump=[&](const char* name,id<MTLBuffer>b){writeData(dir/name,b.contents,b.length);};
            dump("vertices.bin",s.vertices);dump("indices.bin",s.indices);dump("offsets.bin",s.meshFirstIndices);dump("instances.bin",s.sceneInstances);
            std::vector<uint32_t> masks;for(auto&o:s.origins)masks.push_back(o.mask);writeData(dir/"masks.bin",masks.data(),masks.size()*4);
            std::vector<OpaqueDraw> draws=s.authoredOpaque;if(expectedCityRasterPackets)draws.insert(draws.end(),s.cityOpaque.begin(),s.cityOpaque.end());static_assert(sizeof(OpaqueDraw)==12);
            writeData(dir/"draws.bin",draws.data(),draws.size()*12);
            stageTexture(cb,depth,4,dir/"depth.r32");stageTexture(cb,textures[0],8,dir/"tensor.rgba16f");
            NSDictionary* info=@{@"width":@(scene.width),@"height":@(scene.height),@"tensorWidth":@(textures[0].width),@"tensorHeight":@(textures[0].height),@"tensorFormat":@(textures[0].pixelFormat),@"instances":@(s.origins.size()),@"draws":@(draws.size()),@"authoredDraws":@(s.authoredOpaque.size()),@"geometryCount":@(s.meshFirstIndices.length/4),@"frame":@(demand.frame.samplePosition),@"flags":@(scene.interFlags)};
            [[NSJSONSerialization dataWithJSONObject:info options:NSJSONWritingPrettyPrinted error:nil] writeToFile:@((dir/"meta.json").c_str()) atomically:YES];
        }
