#include <algorithm>
#include <cmath>
#include <stdexcept>
namespace macfilm::facade {
inline size_t Pass::mountCount(uint32_t kit) const noexcept {
    return std::count_if(mounts_.begin(),mounts_.end(),[&](const auto& m){return m.source.kit==kit;});
}
inline std::unique_ptr<Pass> Pass::create(id<MTLDevice> device,id<MTLLibrary> lib,NSDictionary* bindings,const boo::scene::Catalog& catalog,std::string& error) {
    error.clear();try {
        auto need=[](bool ok,const char* msg){if(!ok)throw std::runtime_error(msg);};
        need(device && lib && [bindings isKindOfClass:[NSDictionary class]],"Facade device, library or binding map unavailable");
        NSDictionary* vs=@{@"Scene":@0,@"Draw":@1,@"sceneInstances":@2,@"meshFirstIndices":@3,@"vertices":@4,@"indices":@5};
        NSDictionary* ps=@{@"Scene":@0};
        for(NSString* stage in @[@"VSMain",@"PSMediaFacade"]) {
            NSDictionary* expected=[stage isEqual:@"VSMain"] ? vs : ps;NSDictionary* got=bindings[stage];
            need([got isKindOfClass:[NSDictionary class]] && got.count==expected.count,"Facade shader ABI changed");
            for(NSString* name in expected){id entry=got[name];need([entry isKindOfClass:[NSArray class]] && [entry count]==2 && [entry[0] isEqual:@"buffer"] && [entry[1] isEqual:expected[name]],"Facade binding slot changed");}
        }
        auto out=std::unique_ptr<Pass>(new Pass);out->device_=device;
        auto makePipeline=[&](bool color) {
            auto d=[MTLRenderPipelineDescriptor new];d.vertexFunction=[lib newFunctionWithName:@"VSMain"];
            d.fragmentFunction=color ? [lib newFunctionWithName:@"PSMediaFacade"] : nil;
            d.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA16Float;d.colorAttachments[1].pixelFormat=MTLPixelFormatR32Float;d.colorAttachments[7].pixelFormat=MTLPixelFormatR32Float;
            if(!color)for(int i : {0,1,7})d.colorAttachments[i].writeMask=MTLColorWriteMaskNone;
            d.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;NSError* why=nil;
            auto p=[device newRenderPipelineStateWithDescriptor:d error:&why];need(p,why.localizedDescription.UTF8String);return p;
        };
        out->depthPipeline_=makePipeline(false);out->colorPipeline_=makePipeline(true);
        auto d=[MTLDepthStencilDescriptor new];d.depthCompareFunction=MTLCompareFunctionLessEqual;d.depthWriteEnabled=YES;out->preDepth_=[device newDepthStencilStateWithDescriptor:d];
        d.depthCompareFunction=MTLCompareFunctionEqual;d.depthWriteEnabled=NO;out->equalDepth_=[device newDepthStencilStateWithDescriptor:d];need(out->preDepth_&&out->equalDepth_,"Facade depth states unavailable");
        for(uint32_t kit=0;kit<3;++kit){
            const char* names[]{"shanghai_trestle","shenzhen_evtol","taipei_101_hero"};
            auto found=std::find_if(catalog.meshes().begin(),catalog.meshes().end(),[&](const auto& m){return m.name==names[kit];});
            need(found!=catalog.meshes().end(),"Facade source mesh unavailable");
            auto generated=boo::buildCityMediaFacades(kit,found->data);need(!generated.empty(),"Facade source asset CRC or mounts invalid");
            for(auto& source:generated){
                need(!source.mesh.vertices.empty()&&!source.mesh.indices.empty()&&!source.mesh.submeshes.empty(),"Empty facade mesh");
                Mount m{};m.source=std::move(source);auto& mesh=m.source.mesh;std::vector<uint32_t> first;
                for(const auto& sub:mesh.submeshes){need(sub.part==boo::kMediaFacadeBand && (sub.material==2||sub.material==11) && uint64_t(sub.firstIndex)+sub.indexCount<=mesh.indices.size(),"Invalid facade submesh");first.push_back(sub.firstIndex);}
                m.vertices=[device newBufferWithBytes:mesh.vertices.data() length:mesh.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
                m.indices=[device newBufferWithBytes:mesh.indices.data() length:mesh.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
                m.first=[device newBufferWithBytes:first.data() length:first.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];need(m.vertices&&m.indices&&m.first,"Facade geometry allocation failed");
                out->mounts_.push_back(std::move(m));
            }
        }
        return out;
    }catch(const std::exception& e){error=e.what();return {};}
}
inline bool Pass::encode(id<MTLRenderCommandEncoder> encoder,const boo::mac::FilmSceneConstants& supplied,float seconds,bool filmCameraLive,size_t maxMounts,size_t& packets,std::string& error) const {
    packets=0;error.clear();try {
        auto need=[](bool ok,const char* msg){if(!ok)throw std::runtime_error(msg);};
        need(encoder && std::isfinite(seconds) && seconds>=0 && seconds<360 && supplied.width && supplied.height && supplied.width<=16384 && supplied.height<=16384 && supplied.act<3,"Invalid facade frame");
        auto finite=[](const float* v,size_t n){return std::all_of(v,v+n,[](float x){return std::isfinite(x);});};
        need(finite(supplied.eye,3)&&finite(supplied.right,3)&&finite(supplied.up,3)&&finite(supplied.forward,3)&&std::isfinite(supplied.fov)&&supplied.fov>0&&supplied.fov<3.142f&&std::isfinite(supplied.aspect)&&supplied.aspect>0&&std::isfinite(supplied.time)&&std::isfinite(supplied.day)&&std::isfinite(supplied.reveal),"Invalid facade camera or constants");
        const bool lite=(supplied.interFlags&(1u<<20))!=0,orbital=(supplied.showFlags&128u)!=0,lamps=(supplied.interFlags&4u)!=0;
        const uint32_t aov=(supplied.interFlags>>8u)&15u;
        // Modes requiring a different framebuffer or unknown scene resources remain off.
        if(supplied.interFlags&(1u|2u|8u|16u|32u|(3u<<15)|(1u<<17)|(1u<<18)|(1u<<19)|(1u<<22)|(1u<<25)))return true;
        auto cue=boo::evaluateMediaFacadeState(boo::ShowVisualMode::FullFilm360s,supplied.act,seconds,orbital,filmCameraLive,false,lamps,aov,lite?boo::QualityPresetId::Lite:boo::QualityPresetId::Balanced,{});
        if(!cue.active)return true;
        auto scene=supplied;scene.interFlags|=1u<<31;
        struct Prepared {const Mount* mount;id<MTLBuffer> instances;};std::vector<Prepared> ready;
        for(const auto& mount:mounts_){
            if(mount.source.kit!=scene.act || ready.size()>=maxMounts)continue;
            auto& mesh=mount.source.mesh;std::vector<macfilm::originalcity::InstanceData> instances;instances.reserve(mesh.submeshes.size());
            auto kit=macfilm::taipeiPlacement(seconds);float pos[3]{},scale=1;
            if(scene.act==2){pos[0]=kit.x;pos[1]=kit.y;pos[2]=kit.z;scale=kit.scale;}
            auto seed=(uint32_t(cue.mode)<<24)|(uint32_t(cue.fade01)<<16)|(uint32_t(mount.source.aspectByte)<<8)|mount.source.phaseSeed;
            for(size_t i=0;i<mesh.submeshes.size();++i){const auto& sub=mesh.submeshes[i];macfilm::originalcity::DrawConstants d{};boo::writeModelTransform(d.rows,pos,0,0,0,scale);d.mat=sub.material;d.part=sub.part;
                macfilm::originalcity::InstanceData instance{};need(macfilm::originalcity::fillInstanceData(d,uint32_t(i),seed,instance),"Invalid facade transform");instances.push_back(instance);}
            auto buf=[device_ newBufferWithBytes:instances.data() length:instances.size()*sizeof(instances[0]) options:MTLResourceStorageModeShared];need(buf,"Facade instance allocation failed");ready.push_back({&mount,buf});
        }
        if(ready.empty())return true;
        [encoder setCullMode:MTLCullModeNone];[encoder setFrontFacingWinding:MTLWindingClockwise];
        for(bool color : {false,true}){
            [encoder setRenderPipelineState:color?colorPipeline_:depthPipeline_];[encoder setDepthStencilState:color?equalDepth_:preDepth_];
            [encoder setVertexBytes:&scene length:sizeof(scene) atIndex:0];if(color)[encoder setFragmentBytes:&scene length:sizeof(scene) atIndex:0];
            for(const auto& r:ready){[encoder setVertexBuffer:r.instances offset:0 atIndex:2];[encoder setVertexBuffer:r.mount->first offset:0 atIndex:3];[encoder setVertexBuffer:r.mount->vertices offset:0 atIndex:4];[encoder setVertexBuffer:r.mount->indices offset:0 atIndex:5];
                const auto kit=macfilm::taipeiPlacement(seconds);for(size_t i=0;i<r.mount->source.mesh.submeshes.size();++i){Draw d{{kit.x,kit.y,kit.z,.08f/kit.scale},uint32_t(i)};[encoder setVertexBytes:&d length:sizeof(d) atIndex:1];[encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:r.mount->source.mesh.submeshes[i].indexCount];if(color)++packets;}}
        }
        return true;
    }catch(const std::exception& e){error=e.what();return false;}
}
}
