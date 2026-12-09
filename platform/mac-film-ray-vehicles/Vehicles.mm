#include "Vehicles.hpp"
#include "../mac-film-city-motion/CityMotion.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>
namespace macfilm::rays {
namespace {
using namespace boo;
#include "VehiclePose.inc"
class Vehicles final : public GeneratedGeometry {
    std::vector<scene::Mesh> models;
    bool corridors, includeCityMotion;
    size_t baseModelCount=0;
    citymotion::Scene cityMotion;
    std::array<uint32_t,citymotion::MeshCount> cityMeshIds{};

  public:
    Vehicles(std::string_view language, bool enable, bool motion) : corridors(enable), includeCityMotion(motion) {
        auto add = [&](uint32_t kit, const char *name, Bmesh m) {
            std::string why;
            if (!validateBmesh(m, &why) || m.submeshes.empty())
                throw std::runtime_error(std::string(name) + ": " + why);
            models.push_back({kit, name, std::move(m)});
        };
        // Source generation order within each kit. Shared Catalog::load requires
        // the original non-fallback city kits before the atlas can be created.
        for (unsigned kit = 0; kit < 3; kit++) {
            if (kit == 1) {
                add(kit, "Waterfront lift rails", buildCityLift(kWaterfrontLiftRails));
                add(kit, "Waterfront lift cab", buildCityLift(kWaterfrontLiftCab));
            }
            if (kit == 2) {
                add(kit, "Observatory lift shaft", buildCityLift(kObservatoryLiftShaft));
                add(kit, "Observatory lift cab", buildCityLift(kObservatoryLiftCab));
            }
            add(kit, "Airliner", buildCityAircraft(kSkyPlane));
            if (kit == 0)
                add(kit, "Shanghai police helicopter", buildShanghaiPoliceHelicopter());
            if (kit == 1)
                add(kit, "Shenzhen relay", buildCityAircraft(kShenzhenRelay));
            if (kit == 2) {
                add(kit, "Taipei courier", buildCityAircraft(kSkyDrone));
                add(kit, "Taipei blimp", buildCityBlimp(cityBlimpSigns(language)));
            }
        }
        baseModelCount=models.size();cityMeshIds.fill(UINT32_MAX);
        if(includeCityMotion){
            std::string why;if(!citymotion::Scene::create(cityMotion,why))throw std::runtime_error(why);
            for(auto mesh : {citymotion::ShanghaiVessel,citymotion::ShenzhenPatrol,citymotion::PortBuoy,citymotion::StarboardBuoy}){
                const auto kit=mesh==citymotion::ShanghaiVessel ? 0u : 1u;
                cityMeshIds[mesh]=uint32_t(models.size());
                add(kit,"Original city-motion solid",cityMotion.meshes()[mesh]);
            }
        }
    }
    const std::vector<scene::Mesh> &meshes() const noexcept override { return models; }
    bool packets(const FrameContext &f, const scene::Evaluation &e, std::vector<scene::Packet> &out,
                 std::string &why) const override {
        if(includeCityMotion){why="City-motion ray packets require the validated camera and viewport";out.clear();return false;}
        return vehiclePackets(f,e,out,why);
    }
    bool vehiclePackets(const FrameContext &f,const scene::Evaluation &e,std::vector<scene::Packet>&out,std::string&why) const {
        why.clear();
        out.clear();
        constexpr auto mode = ShowVisualMode::FullFilm360s;
        if (f.sampleRate <= 0 || f.samplePosition < 0 || f.samplePosition >= 360ll * f.sampleRate ||
            f.playbackMode != PlaybackMode::FullFilm || f.interactive.exploreActive ||
            f.interactive.blendWeight != 0 || !std::isfinite(f.motionScale)) {
            why = "Vehicle packets require a valid canonical full-film frame";
            return false;
        }
        float t = float(double(f.samplePosition) / f.sampleRate);
        auto river = shanghaiRiverSample(mode, f);
        float sceneTime = river >= 0 ? float(double(river) / f.sampleRate) : t;
        bool orbital = isOrbitalCutaway(mode, f);
        unsigned act = river >= 0 ? 0 : t >= 245 && t < 275 ? 1 : 2;
        if (e.filmTime != t || e.sceneTime != sceneTime || e.river != (river >= 0) ||
            e.orbital != orbital || e.activeKit != act) {
            why = "Vehicle inputs disagree with evaluated frame";
            return false;
        }
        if (orbital)
            return true;
        GraphicsFeatureSwitches switches{};
        switches.noAirspaceCorridors = !corridors;
        bool jet =
            isAirspaceCorridorsActive(mode, act, t, orbital, river >= 0, false, false, switches) &&
            (act == 0 || act == 2);
        std::vector<scene::Packet> more;
        for (unsigned i = 0; i < baseModelCount; i++) {
            auto &m = models[i];
            for (unsigned j = 0; j < m.data.submeshes.size(); j++) {
                auto &sub = m.data.submeshes[j];
                if (!(e.river ? m.kit == act : scene::sourceFullFilmPartActive(m.kit, sub.part, t)))
                    continue;
                auto emit = [&](uint32_t actor, const float *rows, std::vector<scene::Packet> &dst) {
                    std::array<float, 12> w;
                    std::copy_n(rows, 12, w.begin());
                    auto mat = sub.material;
                    dst.push_back({i, j, m.kit, sub.part, mat, actor, sub.firstIndex, sub.indexCount,
                                   mat == 29 || mat == 36,
                                   mat == 3 || mat == 4 || mat == 18 || mat == 35 || mat == 40, w});
                };
                emit(0, Pose{}.transform({sub, m.kit}, f, sceneTime).rows, out);
                if (m.kit == 2 && sub.part == kSkyPlane)
                    emit(1, Pose{}.transform({sub, m.kit}, f, sceneTime, true).rows, out);
                if (jet && m.kit == act && sub.part == kSkyPlane) {
                    const auto p = act == 0 ? shanghaiCorridorJetPose(sceneTime, cityFlightMotion(f))
                                            : taipeiSongshanJetPose(t, cityFlightMotion(f));
                    float rows[12];
                    writeModelTransform(rows, p.center.data(), p.yaw, p.pitch, p.roll, p.scale);
                    emit(10, rows, more);
                }
            }
        }
        out.insert(out.end(), more.begin(), more.end());
        return true;
    }
    bool packets(const FrameContext& f,const scene::Evaluation& e,const M1CameraState& camera,float aspect,
                 std::vector<scene::Packet>& out,std::string& why) const override {
        if(!vehiclePackets(f,e,out,why))return false;
        if(!includeCityMotion)return true;
        std::vector<citymotion::Packet> motion;
        if(!cityMotion.evaluate(f,camera,aspect,motion,why)){out.clear();return false;}
        for(const auto& p:motion){
            if(p.rasterOnly)continue;
            auto id=cityMeshIds.at(p.mesh);
            if(id==UINT32_MAX || id>=models.size() || p.submesh>=models[id].data.submeshes.size()){
                out.clear();why="City-motion ray mesh identity unavailable";return false;
            }
            const auto& model=models[id];const auto& sub=model.data.submeshes[p.submesh];
            out.push_back({id,p.submesh,model.kit,sub.part,sub.material,p.actor,sub.firstIndex,sub.indexCount,false,false,p.world});
        }
        return true;
    }
};
} // namespace
std::shared_ptr<const GeneratedGeometry> makeFilmVehicles(std::string_view tag, bool corridors,
                                                          std::string &why) {
    return makeFilmVehicles(tag,corridors,false,why);
}
std::shared_ptr<const GeneratedGeometry> makeFilmVehicles(std::string_view tag,bool corridors,bool includeCityMotion,std::string&why) {
    why.clear();
    try {
        return std::make_shared<Vehicles>(tag, corridors, includeCityMotion);
    } catch (const std::exception &e) {
        why = e.what();
        return {};
    }
}
} // namespace macfilm::rays
