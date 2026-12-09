#import "MetalCityBuffers.hpp"
#include "../mac-film-scene-constants/MetalDraw.hpp"
#include <algorithm>
#include <cmath>
#include <limits>
#include <stdexcept>
namespace macfilm::citycache {
namespace {
id<MTLBuffer> buffer(id<MTLDevice> device,const void* bytes,size_t length){
    if(!bytes||!length||length>NSUIntegerMax)throw std::runtime_error("Invalid city buffer size");
    auto out=[device newBufferWithBytes:bytes length:length options:MTLResourceStorageModeShared];
    if(!out)throw std::runtime_error("Metal city buffer allocation failed");return out;
}
using Draw = boo::mac::MetalDraw;
}
std::shared_ptr<const MetalCityBuffers> MetalCityBuffers::create(id<MTLDevice> device,std::shared_ptr<const Geometry> geometry,std::string& error){
    error.clear();try {
        if(!device||!geometry)throw std::invalid_argument("Metal city cache requires a device and geometry");
        const auto& v=geometry->vertices();const auto& i=geometry->indices();const auto& f=geometry->firstIndices();
        if(v.size()>SIZE_MAX/sizeof(v[0])||i.size()>SIZE_MAX/sizeof(i[0])||f.size()>SIZE_MAX/sizeof(f[0]))throw std::runtime_error("City geometry size overflow");
        auto out=std::shared_ptr<MetalCityBuffers>(new MetalCityBuffers);out->device_=device;out->geometry_=std::move(geometry);
        out->vertices_=buffer(device,v.data(),v.size()*sizeof(v[0]));out->indices_=buffer(device,i.data(),i.size()*sizeof(i[0]));out->first_=buffer(device,f.data(),f.size()*sizeof(f[0]));
        out->vertices_.label=@"Cached source city vertices";out->indices_.label=@"Cached source city indices";out->first_.label=@"Cached source city submeshes";return out;
    }catch(const std::exception& e){error=e.what();return {};}
}
std::shared_ptr<const MetalCityLease> MetalCityBuffers::stage(std::shared_ptr<const Frame> frame,std::string& error)const {
    error.clear();try {
        if(!frame||frame->geometry.get()!=geometry_.get()||frame->instances.size()!=frame->identities.size())throw std::runtime_error("City frame belongs to another geometry or has missing identities");
        const auto& layout=geometry_->catalog().cityModules();size_t cursor=0;
        for(const auto& b:frame->batches){
            if(b.first!=cursor||!b.count||uint64_t(b.first)+b.count>frame->instances.size()||b.module>=layout.modules.size()||b.submesh>=layout.modules[b.module].submeshes.size())throw std::runtime_error("Invalid city batch range");
            const auto& sub=layout.modules[b.module].submeshes[b.submesh];if(b.vertexCount!=sub.indexCount)throw std::runtime_error("City batch index count changed");
            for(size_t n=b.first;n<uint64_t(b.first)+b.count;++n){const auto& id=frame->identities[n];const auto& instance=frame->instances[n];
                if(id.module!=b.module||id.submesh!=b.submesh||id.placement>=layout.placements.size()||!geometry_->references(id.module,id.submesh,instance.meshId))throw std::runtime_error("Invalid city source identity");
                const auto& p=layout.placements[id.placement];const uint32_t flags=(sub.part&0xffffu)|(id.module!=p.modules[2]?1u<<24:0u);
                if(std::find(p.modules.begin(),p.modules.end(),id.module)==p.modules.end()||instance.materialSlice!=sub.material||instance.buildingSeed!=p.seed||instance.flags!=flags)throw std::runtime_error("City source material, seed or LOD changed");
                for(float value:instance.world)if(!std::isfinite(value))throw std::runtime_error("Non-finite city world matrix");
                for(float value:instance.worldToObject)if(!std::isfinite(value))throw std::runtime_error("Non-finite city inverse matrix");
            }
            cursor+=b.count;
        }
        if(cursor!=frame->instances.size())throw std::runtime_error("Incomplete city batch coverage");
        if(frame->instances.size()>SIZE_MAX/sizeof(Instance))throw std::runtime_error("City instance buffer size overflow");
        auto lease=std::shared_ptr<MetalCityLease>(new MetalCityLease);lease->device_=device_;lease->geometry_=geometry_;
        lease->vertices_=vertices_;lease->indices_=indices_;lease->first_=first_;lease->batches_=frame->batches;lease->instanceCount_=frame->instances.size();lease->skippedGlass_=frame->skippedGlass;lease->skippedCutout_=frame->skippedCutout;
        if(!frame->instances.empty()){lease->instances_=buffer(device_,frame->instances.data(),frame->instances.size()*sizeof(Instance));lease->instances_.label=@"Prepared source city instances";}
        return lease;
    }catch(const std::exception& e){error=e.what();return {};}
}
bool MetalCityLease::retainUntilCompleted(id<MTLCommandBuffer> command,std::string& error)const {
    error.clear();try {
        if(!command||command.device!=device_||command.status>=MTLCommandBufferStatusCommitted)throw std::runtime_error("City command buffer is unavailable or already committed");
        auto hold=shared_from_this();[command addCompletedHandler:^(id<MTLCommandBuffer>){(void)hold;}];return true;
    }catch(const std::exception& e){error=e.what();return false;}
}
bool MetalCityLease::encode(id<MTLCommandBuffer> command,id<MTLRenderCommandEncoder> encoder,MetalCitySlots slots,const std::array<float,4>& kit,std::string& error)const {
    error.clear();try{
        if(!command||!encoder||command.device!=device_||command.status>=MTLCommandBufferStatusCommitted)throw std::runtime_error("City command buffer is unavailable or already committed");
        const NSUInteger v[]{slots.vertices,slots.indices,slots.instances,slots.firstIndices,slots.vertexDraw};
        for(size_t i=0;i<5;++i){if(v[i]>=31)throw std::runtime_error("City vertex resource slot out of range");for(size_t j=0;j<i;++j)if(v[i]==v[j])throw std::runtime_error("City vertex resource slots overlap");}
        if(slots.fragmentDraw>=31)throw std::runtime_error("City fragment resource slot out of range");
        for(float x:kit)if(!std::isfinite(x))throw std::runtime_error("Non-finite city kit constants");
        if(kit[3]<=0)throw std::runtime_error("Invalid city kit scale");
        if(batches_.empty())return true;
        if(!instances_)throw std::runtime_error("City instances unavailable");
        // The completion handler owns immutable static and per-frame buffers
        // even when the host deliberately creates an unretained command buffer.
        if(!retainUntilCompleted(command,error))return false;
        [encoder setVertexBuffer:vertices_ offset:0 atIndex:slots.vertices];[encoder setVertexBuffer:indices_ offset:0 atIndex:slots.indices];
        [encoder setVertexBuffer:instances_ offset:0 atIndex:slots.instances];[encoder setVertexBuffer:first_ offset:0 atIndex:slots.firstIndices];
        for(const auto& batch:batches_){Draw d{{kit[0],kit[1],kit[2],kit[3]},batch.first};
            [encoder setVertexBytes:&d length:sizeof(d) atIndex:slots.vertexDraw];[encoder setFragmentBytes:&d length:sizeof(d) atIndex:slots.fragmentDraw];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:batch.vertexCount instanceCount:batch.count];}
        return true;
    }catch(const std::exception& e){error=e.what();return false;}
}
}
