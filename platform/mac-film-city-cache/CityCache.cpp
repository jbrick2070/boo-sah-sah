#include "CityCache.hpp"
#include <algorithm>
#include <limits>
#include <stdexcept>
#include <utility>
namespace macfilm::citycache {
std::shared_ptr<const Geometry> Geometry::create(std::shared_ptr<const boo::scene::Catalog> catalog,std::string& error) {
    error.clear();try {
        if(!catalog)throw std::runtime_error("City cache needs a retained catalog");
        auto out=std::shared_ptr<Geometry>(new Geometry);out->catalog_=std::move(catalog);
        const auto& layout=out->catalog_->cityModules();out->modules_.resize(layout.modules.size());
        for(size_t m=0;m<layout.modules.size();++m) {
            const auto& mesh=layout.modules[m];
            for(int axis=0;axis<3;++axis)if(!std::isfinite(mesh.bounds[axis])||!std::isfinite(mesh.bounds[axis+3])||mesh.bounds[axis]>mesh.bounds[axis+3])throw std::runtime_error("Invalid city geometry bounds");
            for(const auto& vertex:mesh.vertices)for(int axis=0;axis<3;++axis)if(!std::isfinite(vertex.positionMaterial[axis])||vertex.positionMaterial[axis]<mesh.bounds[axis]||vertex.positionMaterial[axis]>mesh.bounds[axis+3])throw std::runtime_error("City vertex exceeds geometry bounds");
            if(out->vertices_.size()+mesh.vertices.size()>UINT32_MAX || out->indices_.size()+mesh.indices.size()>UINT32_MAX || out->firstIndices_.size()+mesh.submeshes.size()>UINT32_MAX) throw std::runtime_error("City geometry exceeds 32-bit indices");
            const uint32_t vb=uint32_t(out->vertices_.size()),ib=uint32_t(out->indices_.size());
            out->vertices_.insert(out->vertices_.end(),mesh.vertices.begin(),mesh.vertices.end());
            for(auto i:mesh.indices){if(i>=mesh.vertices.size())throw std::runtime_error("City geometry index out of range");out->indices_.push_back(vb+i);}
            for(const auto& sub:mesh.submeshes){
                if(uint64_t(sub.firstIndex)+sub.indexCount>mesh.indices.size())throw std::runtime_error("City geometry submesh out of range");
                const uint32_t id=uint32_t(out->firstIndices_.size());out->firstIndices_.push_back(ib+sub.firstIndex);
                out->modules_[m].push_back({id,sub.firstIndex,sub.indexCount,sub.material,sub.part});
            }
        }
        return out;
    }catch(const std::exception& e){error=e.what();return {};}
}
bool Geometry::references(uint32_t module,uint32_t submesh,uint32_t meshId)const noexcept {
    return module<modules_.size()&&submesh<modules_[module].size()&&modules_[module][submesh].id==meshId;
}
bool Geometry::prepare(const boo::scene::Evaluation& evaluation,Frame& out,std::string& error)const {
    out={};error.clear();try {
        out.geometry=shared_from_this();out.filmTime=evaluation.filmTime;const auto& layout=catalog_->cityModules();
        for(const auto& p:evaluation.cityPackets){
            if(p.rayOnly){++out.skippedRay;continue;}if(p.glassCandidate){++out.skippedGlass;continue;}if(p.cutout){++out.skippedCutout;continue;}
            if(p.module>=modules_.size() || p.placement>=layout.placements.size() || p.submesh>=modules_[p.module].size())throw std::runtime_error("Invalid city source module, submesh or placement");
            const auto& sub=modules_[p.module][p.submesh];const auto& place=layout.placements[p.placement];
            const auto part=(sub.part&0xffffu)|(p.module!=place.modules[2]?1u<<24:0u);
            if(sub.firstIndex!=p.firstIndex||sub.indexCount!=p.indexCount||sub.material!=p.material||sub.part!=p.sourcePart||p.shaderPart!=part||place.seed!=p.seed||place.kit!=p.kit||std::find(place.modules.begin(),place.modules.end(),p.module)==place.modules.end())throw std::runtime_error("City packet metadata mismatch");
            macfilm::originalcity::DrawConstants dc{};std::copy(p.world.begin(),p.world.end(),dc.rows);dc.mat=p.material;dc.part=p.shaderPart;
            Instance inst{};if(!macfilm::originalcity::fillInstanceData(dc,sub.id,p.seed,inst))throw std::runtime_error("City transform cannot be inverted");
            if(out.instances.size()>=UINT32_MAX)throw std::runtime_error("Too many city instances");
            uint32_t position=uint32_t(out.instances.size());out.instances.push_back(inst);out.identities.push_back({p.module,p.submesh,p.placement});
            if(!out.batches.empty()&&out.batches.back().module==p.module&&out.batches.back().submesh==p.submesh&&out.batches.back().first+out.batches.back().count==position)++out.batches.back().count;
            else out.batches.push_back({position,1,sub.indexCount,p.module,p.submesh});
        }
        return true;
    }catch(const std::exception& e){out={};error=e.what();return false;}
}
Worker::Worker(std::shared_ptr<const Geometry> geometry):geometry_(std::move(geometry)) {
    if(!geometry_)throw std::invalid_argument("City worker needs a retained geometry cache");
    thread_=std::thread(&Worker::run,this);
}
Worker::~Worker(){ {std::lock_guard lock(mutex_);stopped_=true;pending_.reset();}wake_.notify_one();if(thread_.joinable())thread_.join(); }
uint64_t Worker::submit(const boo::FrameContext& frame,const boo::M1CameraState& camera,const boo::scene::EvaluationOptions& options) {
    std::lock_guard lock(mutex_);
    if(latest_==UINT64_MAX)throw std::overflow_error("City request token exhausted");
    auto token=++latest_;published_={};pending_.reset();
    // The worker must never dereference caller-owned data after the frame ends.
    if(frame.transientNoticeText||frame.physxBodies){published_.state=State::Failed;published_.error="City worker cannot capture caller-owned frame pointers";}
    else {pending_=Job{token,frame,camera,options};published_.state=State::Pending;wake_.notify_one();}
    return token;
}
Poll Worker::poll(uint64_t token)const {
    std::lock_guard lock(mutex_);if(token==0||token>latest_)return {};if(token<latest_)return {State::Superseded,{},{}};return published_;
}
void Worker::run(){
    for(;;){
        Job job{};{std::unique_lock lock(mutex_);wake_.wait(lock,[&]{return stopped_||pending_.has_value();});if(stopped_)return;job=*pending_;pending_.reset();}
        Poll completed;try {
            boo::scene::Evaluation eval;std::string error;
            if(!boo::scene::evaluate(geometry_->catalog(),job.frame,job.camera,eval,error,job.options)){completed.state=State::Failed;completed.error=error;}
            else {auto data=std::make_shared<Frame>();if(!geometry_->prepare(eval,*data,error)){completed.state=State::Failed;completed.error=error;}else{completed.state=State::Ready;completed.frame=std::move(data);}}
        }catch(const std::exception& e){completed.state=State::Failed;completed.error=e.what();}
        {std::lock_guard lock(mutex_);if(!stopped_&&job.token==latest_)published_=std::move(completed);}
    }
}
}
