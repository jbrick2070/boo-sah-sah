#pragma once
#import "MetalCityBuffers.hpp"
namespace macfilm::citycache {
// Owner-thread API. A repeated, exactly identical input may reuse a prepared
// GPU lease; every other state stays on the caller's synchronous city fallback.
struct ExactCityRequest {
    boo::FrameContext frame{};boo::M1CameraState camera{};
    uint32_t width=0,height=0;uint64_t timeline=0,editionToken=0;bool timingValid=false,traceCity=false;
};
enum class ExactCityState {Fallback,Pending,Ready,Failed};
struct ExactCityResult {ExactCityState state=ExactCityState::Fallback;uint64_t token=0;std::shared_ptr<const MetalCityLease> lease;std::string reason;};
class ExactCityController {
public:
    static std::unique_ptr<ExactCityController> create(id<MTLDevice>,std::shared_ptr<const boo::scene::Catalog>,std::string& error);
    ExactCityController(const ExactCityController&)=delete;ExactCityController& operator=(const ExactCityController&)=delete;
    ExactCityResult step(const ExactCityRequest&);void reset()noexcept;
private:
    ExactCityController()=default;
    std::shared_ptr<const Geometry> geometry_;std::shared_ptr<const MetalCityBuffers> buffers_;
    std::unique_ptr<Worker> worker_;std::optional<ExactCityRequest> request_;
    uint64_t token_=0;std::shared_ptr<const MetalCityLease> lease_;std::string failure_;
};
}
