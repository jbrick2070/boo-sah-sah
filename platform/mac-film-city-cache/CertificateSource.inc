// Shared evaluator SHA-256: 69abd8cdbd80fc2949f20862df95663b07b27718fd1a2349409e050f4ef406fc
// Generated from canonical Windows selector and shared scene evaluator.
// Run extract-certificate.py --write after reviewing source changes.
namespace macfilm::citycache::certsource {
using namespace boo;
struct DrawConstants {float rows[12]{};};
void composeAffine(const float* outer, const float* inner, float* result) noexcept {
    for (int row = 0; row < 3; ++row) {
        const float* a = outer + 4 * row;
        for (int col = 0; col < 4; ++col) {
            result[4 * row + col] = a[0]*inner[col] + a[1]*inner[4+col] + a[2]*inner[8+col];
        }
        result[4 * row + 3] += a[3];
    }
}

void normalize(float v[3]) {float l=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]);for(int c=0;c<3;++c)v[c]/=std::max(l,1e-6f);}
void cross(const float a[3],const float b[3],float r[3]) {r[0]=a[1]*b[2]-a[2]*b[1];r[1]=a[2]*b[0]-a[0]*b[2];r[2]=a[0]*b[1]-a[1]*b[0];}
struct CityChunk {uint32_t kit=0;std::array<float,3> center{};float radius=0;std::vector<uint32_t> placements;};
struct SelectedPlacement {uint32_t id;std::array<float,3> detailScale;};
struct ModuleSelection {std::vector<SelectedPlacement> visible,rayOnly;};
struct CityBuilder {const CityModuleLayout& city;std::vector<CityChunk> chunks;
    void buildChunks() {
        std::map<std::tuple<uint32_t,int32_t,int32_t>, std::vector<uint32_t>> cells;
        for (uint32_t i=0; i<city.placements.size(); ++i) {
            const auto& p = city.placements[i];
            cells[{p.kit,p.chunk[0],p.chunk[1]}].push_back(i);
        }
        for (auto& [cell,members] : cells) {
            auto& chunk = chunks.emplace_back();
            chunk.kit = std::get<0>(cell);
            chunk.placements = std::move(members);
            std::array<float,3> lo, hi;
            lo.fill(std::numeric_limits<float>::max());
            hi.fill(std::numeric_limits<float>::lowest());
            for (auto idx : chunk.placements) {
                const auto& p = city.placements[idx];
                for (int a=0; a<3; ++a) {
                    lo[a] = std::min(lo[a],p.center[a]-p.radius);
                    hi[a] = std::max(hi[a],p.center[a]+p.radius);
                }
            }
            for (int a=0; a<3; ++a) chunk.center[a] = (lo[a]+hi[a])*0.5f;
            chunk.radius = std::hypot(hi[0]-lo[0],hi[1]-lo[1],hi[2]-lo[2])*0.5f;
        }
    }
};
struct CitySelector {const CityModuleLayout& city;const std::vector<CityChunk>& chunks;std::vector<ModuleSelection> selectedModules;
    void selectCity(const M1CameraState& camera, float aspect, uint32_t activeKit,
                    const DrawConstants& kit, bool trace, CityDrawStats& stats) {
        for (auto& group : selectedModules) {
            group.visible.clear();
            group.rayOnly.clear();
        }
        float forward[3], right[3], up[3];
        for (int a=0; a<3; ++a) forward[a]=camera.target[a]-camera.eye[a];
        normalize(forward); cross(camera.up,forward,right); normalize(right); cross(forward,right,up);
        const float tanY=std::tan(camera.fovYRadians*.5f), tanX=tanY*aspect;
        const float sideX=std::hypot(1.f,tanX), sideY=std::hypot(1.f,tanY);
        const float kitScale=kit.rows[0];
        auto eyeRelative = [&](const std::array<float,3>& center) {
            return std::array<float,3>{
                center[0]*kitScale+kit.rows[3]-camera.eye[0],
                center[1]*kitScale+kit.rows[7]-camera.eye[1],
                center[2]*kitScale+kit.rows[11]-camera.eye[2]
            };
        };
        auto inFrustum = [&](const std::array<float,3>& p, float r) {
            auto project = [&](const float* axis) { return p[0]*axis[0]+p[1]*axis[1]+p[2]*axis[2]; };
            const float z=project(forward);
            return z+r>=.1f && z-r<=3200.f && std::abs(project(right))<=z*tanX+r*sideX
                   && std::abs(project(up))<=z*tanY+r*sideY;
        };
        // The longest reflected/transmitted segment is 180 world units, plus a
        // secondary shadow segment. Retain nearby offscreen casters and reflectors.
        constexpr float rayReach=256.f;
        for (const auto& chunk : chunks) {
            if (chunk.kit!=activeKit) continue;
            stats.cityPlacements+=static_cast<uint32_t>(chunk.placements.size());
            auto center=eyeRelative(chunk.center);
            const float radius=chunk.radius*kitScale;
            bool directChunk=inFrustum(center,radius+.1f);
            if (!directChunk && (!trace || !inFrustum(center,radius+rayReach))) continue;
            for (auto id : chunk.placements) {
                const auto& placement=city.placements[id];
                auto offset=eyeRelative(placement.center);
                const float bounds=placement.radius*kitScale;
                const bool direct=directChunk && inFrustum(offset,bounds+.1f);
                if (!direct && (!trace || !inFrustum(offset,bounds+rayReach))) continue;
                const float distance=std::max(0.f,std::hypot(offset[0],offset[1],offset[2])-bounds);
                const auto unitsPerMeter=activeKit==2 ? kitScale : .08f;
                const auto lod=selectCityModuleLod(distance,unitsPerMeter,placement.seed);
                auto& group=selectedModules[placement.modules[lod]];
                (direct ? group.visible : group.rayOnly).push_back({id,{
                    1.f,cityDetailScale(distance,unitsPerMeter,placement.seed,1),
                    cityDetailScale(distance,unitsPerMeter,placement.seed,2)}});
                if (direct) {
                    ++stats.visibleCityPlacements;
                    ++stats.lodPlacements[lod];
                }
            }
        }
    }
};
float smoother(float v) { v=std::clamp(v,0.f,1.f);return v*v*v*(v*(v*6.f-15.f)+10.f); }
std::array<float,12> taipeiKit(float sceneTime) {
    std::array<float,12> rows{};const uint32_t kit=2,part=0;
    if(kit==2 && part<=8) {
        const float care=smoother((sceneTime-335.5f)/6.f);
        const float pos[]{18.5f+14.5f*care,-9.6f*care,60.f+6.f*care};
        writeModelTransform(rows.data(),pos,0,0,0,.080f-.016f*care); return rows;
    }
    return rows;
}
}
