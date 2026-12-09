#pragma once
#include "../mac-film-original-city/CityPacking.hpp"
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>
namespace macfilm::citycache {
using Instance=macfilm::originalcity::InstanceData;
using Batch=macfilm::originalcity::Batch;
class Geometry;
struct Identity { uint32_t module,submesh,placement; };
struct Frame {
    // A frame retains and identifies the exact immutable geometry it indexes.
    std::shared_ptr<const Geometry> geometry;
    std::vector<Instance> instances;
    std::vector<Identity> identities;
    std::vector<Batch> batches;
    uint32_t skippedGlass=0,skippedCutout=0,skippedRay=0;
    float filmTime=0;
};
class Geometry : public std::enable_shared_from_this<Geometry> {
public:
    // A single immutable packed geometry allocation bound to this catalog.
    static std::shared_ptr<const Geometry> create(std::shared_ptr<const boo::scene::Catalog>,std::string& error);
    const std::vector<boo::BmeshVertex>& vertices()const noexcept{return vertices_;}
    const std::vector<uint32_t>& indices()const noexcept{return indices_;}
    const std::vector<uint32_t>& firstIndices()const noexcept{return firstIndices_;}
    bool references(uint32_t module,uint32_t submesh,uint32_t meshId)const noexcept;
    bool prepare(const boo::scene::Evaluation&,Frame&,std::string& error)const;
    const boo::scene::Catalog& catalog()const noexcept{return *catalog_;}
private:
    struct Sub {uint32_t id,firstIndex,indexCount,material,part;};
    std::shared_ptr<const boo::scene::Catalog> catalog_;
    std::vector<boo::BmeshVertex> vertices_;
    std::vector<uint32_t> indices_,firstIndices_;
    std::vector<std::vector<Sub>> modules_;
};
enum class State { Invalid,Pending,Ready,Failed,Superseded };
struct Poll {State state=State::Invalid;std::shared_ptr<const Frame> frame;std::string error;};
class Worker {
public:
    explicit Worker(std::shared_ptr<const Geometry>);
    ~Worker();
    Worker(const Worker&)=delete;Worker& operator=(const Worker&)=delete;
    // Unique monotonically increasing token for each attempted submission.
    // Caller must use the most recent token and fallback until it is Ready.
    uint64_t submit(const boo::FrameContext&,const boo::M1CameraState&,const boo::scene::EvaluationOptions&);
    Poll poll(uint64_t token)const;
private:
    struct Job {uint64_t token;boo::FrameContext frame;boo::M1CameraState camera;boo::scene::EvaluationOptions options;};
    void run();
    std::shared_ptr<const Geometry> geometry_;
    mutable std::mutex mutex_;std::condition_variable wake_;
    bool stopped_=false;uint64_t latest_=0;
    std::optional<Job> pending_;Poll published_;
    std::thread thread_;
};
}
