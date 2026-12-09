#pragma once
#include "CityCache.hpp"
namespace macfilm::citycache {
struct CertificateResult {bool compatible=false;double maxDisplacement=0;std::string reason;size_t testedPackets=0;};
class SelectionCertificate {
public:
    static std::shared_ptr<const SelectionCertificate> create(std::shared_ptr<const Geometry>,std::string& error);
    // Exact original city-only culling/LOD replay, followed by a conservative
    // source-vertex displacement bound. This does not evaluate authored meshes
    // or enforce request age/camera/cue policy; RecentSchedule handles those.
    CertificateResult check(const boo::FrameContext&,const boo::M1CameraState&,uint32_t width,uint32_t height,bool trace,const Frame&,double limit)const;
private:
    struct Data;
    std::shared_ptr<const Data> data_;
};
}
