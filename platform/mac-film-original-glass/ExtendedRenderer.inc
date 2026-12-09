// Included inside OriginalOpaqueRenderer's implementation. The extended draw shares
// its source resources. Only the procedural Shanghai cabin needs a separate mesh.
+ (BOOL)supportsExtendedGlassSeconds:(float)t { return macfilm::glass::at(t)!=macfilm::glass::Assembly::None; }
- (NSUInteger)originalGlassCopiedPixels {return _originalGlassCopiedPixels;}
- (BOOL)prepareExtendedGlass:(float)seconds width:(NSUInteger)width height:(NSUInteger)height error:(NSError **)error {
    _extendedInstances=nil;_extendedPackets.clear();
    if(![self prepareOriginalGlassWithError:error])return NO;
    try {
        using namespace macfilm::glass;
        const auto assembly=at(seconds);need(assembly!=Assembly::None && width && height,"Unsupported extended glass cue or size");
        boo::FrameContext frame{};frame.samplePosition=int64_t(double(seconds)*48000);frame.motionScale=1;
        const auto camera=macfilm::filmCamera(frame.samplePosition);
        if(assembly==Assembly::Police){
            const auto river=boo::shanghaiRiverSample(boo::ShowVisualMode::FullFilm360s,frame);
            need(river>=0,"Missing Shanghai river sample");_extendedRiver=true;_extendedSceneTime=float(double(river)/frame.sampleRate);_extendedAct=0;
            if(!_policeGlassMesh){
                auto m=boo::buildShanghaiPoliceHelicopter();
                auto buffer=[&](const void* bytes,NSUInteger n){auto b=[_device newBufferWithBytes:bytes length:n options:MTLResourceStorageModeShared];need(b,"Police geometry allocation failed");return b;};
                std::vector<uint32_t> first;for(const auto& sub:m.submeshes)first.push_back(sub.firstIndex);
                auto v=buffer(m.vertices.data(),m.vertices.size()*sizeof(boo::BmeshVertex)), i=buffer(m.indices.data(),m.indices.size()*4), f=buffer(first.data(),first.size()*4);
                _vertices=[_vertices arrayByAddingObject:v];_indices=[_indices arrayByAddingObject:i];_firstIndices=[_firstIndices arrayByAddingObject:f];
                _policeGlassMesh=std::move(m);
            }
            for(uint32_t i=0;i<_policeGlassMesh->submeshes.size();i++) {
                const auto& sub=_policeGlassMesh->submeshes[i];if(!matches(assembly,0,sub.part,sub.material))continue;
                boo::scene::Packet p{};p.mesh=uint32_t(_vertices.count-1);p.submesh=i;p.kit=0;p.part=sub.part;p.material=sub.material;p.glassCandidate=true;
                p.firstIndex=sub.firstIndex;p.indexCount=sub.indexCount;p.world.emplace();macfilm::shanghaiPoliceTransform(p.part,seconds,p.world->data());_extendedPackets.push_back(p);
            }
        } else {
            boo::scene::Evaluation eval;boo::scene::EvaluationOptions opts;opts.aspect=float(width)/height;std::string why;
            const bool ok=boo::scene::evaluate(*_catalog,frame,camera,eval,why,opts);need(ok,why.c_str());
            _extendedRiver=eval.river;_extendedSceneTime=eval.sceneTime;_extendedAct=eval.activeKit;
            for(const auto& p:eval.packets)if(matches(assembly,p.kit,p.part,p.material) ||
                (assembly==Assembly::Crystal && p.kit==6 && p.part==237 && p.material==40))_extendedPackets.push_back(p);
        }
        auto forward=simd_normalize(xyz(camera.target)-xyz(camera.eye)),right=simd_normalize(simd_cross(xyz(camera.up),forward)),up=simd_cross(forward,right);
        float clip[12]{}, fy=1.f/std::tan(camera.fovYRadians*.5f);
        for(int a=0;a<3;a++){clip[a]=right[a]*fy/(float(width)/height);clip[4+a]=up[a]*fy;clip[8+a]=forward[a];}
        for(int r=0;r<3;r++)for(int a=0;a<3;a++)clip[4*r+3]-=clip[4*r+a]*camera.eye[a];
        Bounds bounds;std::vector<Instance> instances;NSUInteger selected=0;
        for(const auto& p:_extendedPackets){
            selected+=matches(assembly,p.kit,p.part,p.material);
            need(p.glassCandidate&&p.world.has_value()&&p.indexCount>0,"Unresolved extended glass");
            for(float v:*p.world)need(std::isfinite(v),"Nonfinite extended glass placement");
            auto a=instance(p);for(float v:a.inv)need(std::isfinite(v),"Singular extended glass placement");instances.push_back(a);
            auto key=std::make_pair(p.mesh,p.submesh);auto it=_glassBoxes.find(key);
            if(it==_glassBoxes.end()){
                const auto& m=assembly==Assembly::Police ? *_policeGlassMesh : _catalog->meshes().at(p.mesh).data;
                const auto& sub=m.submeshes.at(p.submesh);need(sub.firstIndex==p.firstIndex && sub.indexCount==p.indexCount,"Extended glass range mismatch");
                std::array<float,6> box={INFINITY,INFINITY,INFINITY,-INFINITY,-INFINITY,-INFINITY};
                for(uint32_t j=0;j<sub.indexCount;j++){auto& v=m.vertices.at(m.indices.at(sub.firstIndex+j));for(int k=0;k<3;k++){
                    box[k]=std::min(box[k],v.positionMaterial[k]);box[3+k]=std::max(box[3+k],v.positionMaterial[k]);}}
                it=_glassBoxes.emplace(key,box).first;
            }
            bounds.include(it->second.data(),it->second.data()+3,p.world->data(),clip);
        }
        need(selected>0,"Missing original extended glass assembly");
        if(assembly==Assembly::Crystal)need(instances.size()>selected,"Missing original dawn window");
        _extendedRect=bounds.rectangle(uint32_t(width),uint32_t(height));
        _extendedInstances=[_device newBufferWithBytes:instances.data() length:instances.size()*sizeof(Instance) options:MTLResourceStorageModeShared];
        need(_extendedInstances,"Extended glass instance allocation failed");_extendedSeconds=seconds;_extendedWidth=width;_extendedHeight=height;return YES;
    } catch(const std::exception& e){if(error)*error=[NSError errorWithDomain:@"OriginalGlassPreflight" code:1 userInfo:@{NSLocalizedDescriptionKey:@(e.what())}];return NO;}
}
- (id<MTLTexture>)encodeExtendedGlass:(id<MTLCommandBuffer>)command seconds:(float)seconds sceneHDR:(id<MTLTexture>)hdr
    sceneDistance:(id<MTLTexture>)distance hardwareDepth:(id<MTLTexture>)depth snapshotColor:(id<MTLTexture>)colorCopy
    snapshotDistance:(id<MTLTexture>)distanceCopy tensorField:(id<MTLTexture>)field error:(NSError **)error {
    _originalGlassPacketCount=0;_originalGlassCopiedPixels=0;
    if(!_extendedInstances || seconds!=_extendedSeconds || hdr.width!=_extendedWidth || hdr.height!=_extendedHeight){
        if(error)*error=[NSError errorWithDomain:@"OriginalGlassPreflight" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Prepared glass does not match this frame"}];return nil;
    }
    auto b=_extendedRect;auto result=[_glassPass encodeCommand:command sceneHDR:hdr sceneDistance:distance hardwareDepth:depth snapshotColor:colorCopy snapshotDistance:distanceCopy
        copyRegion:MTLRegionMake2D(b.left,b.top,b.right-b.left,b.bottom-b.top)
        draw:^BOOL(id<MTLRenderCommandEncoder> encoder,NSError** why){
            return [self encodeImpl:encoder seconds:seconds width:hdr.width height:hdr.height diagnostic:NO glass:YES extended:YES dawn:NO colorCopy:colorCopy distanceCopy:distanceCopy tensorField:field error:why];
        } error:error];
    if(result)_originalGlassCopiedPixels=NSUInteger(b.right-b.left)*(b.bottom-b.top);
    return result;
}
