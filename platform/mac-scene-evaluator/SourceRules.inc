// Generated from src/render/trilogy_renderer.cpp; run extract-source.py --write.
// Do not edit: the exact source method and pose body are compiled here.
namespace boo::scene::source {
struct DrawConstants { float rows[12]{}; };
struct Part { BmeshSubmesh sub{}; uint32_t kit=0; };
constexpr float kOrchidRoot[3]{0.03f,-2.68f,0.34f};
void composeAffine(const float* outer, const float* inner, float* result) noexcept {
    for (int row = 0; row < 3; ++row) {
        const float* a = outer + 4 * row;
        for (int col = 0; col < 4; ++col) {
            result[4 * row + col] = a[0]*inner[col] + a[1]*inner[4+col] + a[2]*inner[8+col];
        }
        result[4 * row + 3] += a[3];
    }
}

float cityFlightMotion(const FrameContext& f) {
    return boo::cityFlightMotion(f.reducedFlash, f.motionScale);
}

void poseOrchid(DrawConstants& draw, uint32_t part, float reveal, float time,
                float movement, float phase, float rotorWash = 0.f) noexcept {
    const float wind = terraceBreeze(time, phase); // the shared wind field (boo/wind_field.hpp)
    const float nod = std::sin(time*.62f+.65f+phase);
    const float origin[3]{};
    float stem[12];
    writeModelTransform(stem, origin, 0.f, movement*(.043f*nod-.13f*rotorWash),
                        movement*(.07f*wind+.28f*rotorWash), 1.f);
    for (int row=0; row<3; ++row) {
        const float* axis = stem+4*row;
        stem[4*row+3] = kOrchidRoot[row] -
            (axis[0]*kOrchidRoot[0] + axis[1]*kOrchidRoot[1] + axis[2]*kOrchidRoot[2]);
    }
    float rooted[12];
    composeAffine(draw.rows, stem, rooted);
    if (part < 10 || part > 16) {
        std::copy_n(rooted, 12, draw.rows);
        return;
    }
    // These parts were sculpted around the flower's throat. Opposite
    // wings cup toward the viewer together, with a small offset in timing.
    float pitch = 0.f, yaw = 0.f, roll = 0.f;
    if (part <= 14) {
        const float wingPhase = float(part-10)*.58f + phase;
        const float wave = std::sin(time*.97f+wingPhase) + .28f*std::sin(time*1.61f+wingPhase);
        const float side = (part==11 || part==13) ? -1.f : 1.f;
        yaw = part==10 ? 0.f : side*.13f*wave*movement;
        pitch = (part==10 ? .09f : .036f)*wave*movement;
        roll = part>=13 ? side*.065f*wave*movement : 0.f;
    }
    float blade[12];
    writeModelTransform(blade, origin, yaw, pitch, roll, .35f+.65f*reveal);
    composeAffine(rooted, blade, draw.rows);
}

constexpr float kDamperCentre[3] = {0.f, 409.5f, 0.f};  // kit-local, Y up (tools/gen_trilogy_meshes.py: (0,0,409.5) Z up)
constexpr float kDamperPivotY = 426.8f;                  // where its suspension rods meet the tower
uint32_t splitTaipeiDamper(Bmesh& mesh) {
    const size_t subCount = mesh.submeshes.size();
    uint32_t moved = 0;
    for (size_t si = 0; si < subCount; ++si) {
        BmeshSubmesh sub = mesh.submeshes[si];
        if (sub.part != 0u || sub.material != 8u) continue;
        auto inside = [&](uint32_t index) {
            const float* p = mesh.vertices[index].positionMaterial;
            const float dx = p[0] - kDamperCentre[0], dz = p[2] - kDamperCentre[2];
            return std::abs(p[1] - kDamperCentre[1]) <= 3.1f && dx * dx + dz * dz <= 3.0f * 3.0f;
        };
        std::vector<uint32_t> keep, damper;
        keep.reserve(sub.indexCount);
        for (uint32_t t = 0; t < sub.indexCount; t += 3) {
            const uint32_t* tri = &mesh.indices[sub.firstIndex + t];
            auto& to = (inside(tri[0]) && inside(tri[1]) && inside(tri[2])) ? damper : keep;
            to.insert(to.end(), tri, tri + 3);
        }
        if (damper.empty()) continue;
        // The tower keeps the rest of the submesh (its unused tail of index slots is simply not drawn).
        std::copy(keep.begin(), keep.end(), mesh.indices.begin() + sub.firstIndex);
        mesh.submeshes[si].indexCount = static_cast<uint32_t>(keep.size());
        // The damper gets copies of its vertices, tagged with its own part, and its own submesh.
        BmeshSubmesh own = sub;
        own.part = kTaipeiDamperPart;
        own.firstVertex = static_cast<uint32_t>(mesh.vertices.size());
        own.firstIndex = static_cast<uint32_t>(mesh.indices.size());
        std::unordered_map<uint32_t, uint32_t> remap;
        for (uint32_t index : damper) {
            auto [it, fresh] = remap.try_emplace(index, static_cast<uint32_t>(mesh.vertices.size()));
            if (fresh) {
                BmeshVertex v = mesh.vertices[index];
                v.normalPart[3] = float(kTaipeiDamperPart);
                mesh.vertices.push_back(v);
            }
            mesh.indices.push_back(it->second);
        }
        own.vertexCount = static_cast<uint32_t>(mesh.vertices.size()) - own.firstVertex;
        own.indexCount = static_cast<uint32_t>(damper.size());
        mesh.submeshes.push_back(own);
        moved += own.indexCount / 3u;
    }
    return moved;
}
void normalize(float v[3]) {float l=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]);for(int c=0;c<3;++c)v[c]/=std::max(l,1e-6f);}
void cross(const float a[3],const float b[3],float r[3]) {r[0]=a[1]*b[2]-a[2]*b[1];r[1]=a[2]*b[0]-a[0]*b[2];r[2]=a[0]*b[1]-a[1]*b[0];}
struct CityChunk { uint32_t kit=0; std::array<float,3> center{}; float radius=0; std::vector<uint32_t> placements; };
struct SelectedPlacement { uint32_t id; std::array<float,3> detailScale; };
struct ModuleSelection { std::vector<SelectedPlacement> visible,rayOnly; };
struct CityBuilder {
    const CityModuleLayout& city;
    std::vector<CityChunk> chunks;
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
struct CitySelector {
    const CityModuleLayout& city;
    const std::vector<CityChunk>& chunks;
    std::vector<ModuleSelection> selectedModules;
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
struct Selector {
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
    bool isPartActiveInShow(const Part& p,float time) const noexcept {
        const uint32_t pt=p.sub.part;
        const bool hero=p.kit>=4;
        // "Last Light" keeps the dusk sky clean: the blimp joins the city after the opening's 45 s cut.
        if (p.kit==2 && pt==kSkyBlimp && visualMode==ShowVisualMode::FullFilm360s && time<float(kLastLightEnd)) return false;
        // Its banner stands on the terrace only in the full film's opening.
        if (p.kit==2 && (pt==kBannerMast || pt==kBannerCloth))
            return visualMode==ShowVisualMode::FullFilm360s && time<float(kLastLightEnd);
        if (p.kit==2 && (pt==kSkyPlane || pt==kSkyDrone || pt==kSkyBlimp || (pt>=kParcelCase && pt<=kParcelDock)) &&
            visualMode==ShowVisualMode::FullFilm360s && time>=335.5f) return false;
        if(visualMode==ShowVisualMode::SoloRT) {
            return p.kit==2||p.kit==3||(hero&&pt>=200&&pt<=215);
        }
        if(visualMode==ShowVisualMode::SoloTensor) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=219);
        }
        if(visualMode==ShowVisualMode::SoloNPU) {
            return p.kit==2||p.kit==3||(hero&&((pt>=210&&pt<=215)||(pt>=220&&pt<=227)));
        }
        if(visualMode==ShowVisualMode::SoloCUDA) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=215);
        }
        // FullFilm360s 7-act activation
        if(time<45.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=215&&time>=30.5f);
        }
        if(time<100.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=200&&pt<=215);
        }
        if(time<150.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=219);
        }
        if(time<195.f) {
            return p.kit==2||p.kit==3||(hero&&((pt>=210&&pt<=215)||(pt>=220&&pt<=227)));
        }
        if(time<245.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=215);
        }
        if(time<275.f) {
            return p.kit==1; // Act 5 Signal Hijack over Shenzhen Bay eVTOL
        }
        if(time<338.5f) {
            return p.kit==2||p.kit==3||(hero&&((pt>=200&&pt<=207)||(pt>=210&&pt<=227)||(time>=335.5f&&pt>=230&&pt<=249)));
        }
        // Dawn Bathroom / Alcove finale: show distant Taipei 101, Xinyi skyline & Taipei Basin ground/ridges (excluding street trees & rooftop altar)
        if(p.kit==2) return pt==0u||pt==3u||pt==4u||pt==6u||pt==kTaipeiDamperPart;
        return p.kit==3||(hero&&((pt>=210&&pt<=215&&time<341.8f)||(pt>=230&&pt<=249)));
    }
};
// Scoped adapter: exact source iris initialization and baked-pivot blocks.
std::array<float,12> irisTransform(uint32_t pt,const FrameContext& f,float time,const BakedPhysics& physics) {
    Part p{}; p.kit=5; p.sub.part=pt;
    float x=0,y=0,z=0,yaw=0,pitch=0,roll=0,scale=1;
    auto filmBakedPhysics=[&]() -> const BakedPhysics& { return physics; };
                const float iris=std::clamp(f.moodIrisAngle,0.f,1.f);
                const float dir=(pt&1u)?-1.f:1.f;
                x=0.f; y=5.75f; z=5.50f;
                scale=0.96f+0.08f*iris;
                // With the baked mechanism the director's iris value turns the vanes on their pivots
                // (below); without it, the old lean stands in for the opening.
                const bool geared=filmBakedPhysics().find("iris_vane_0")!=nullptr;
                roll=dir*(0.04f*std::sin(time*.32f)+(geared ? 0.f : (iris-.5f)*.12f));
                yaw=.018f*std::sin(time*.4f+float(pt-220));
    const float position[3]={x,y,z};
    float rows[12];
    writeModelTransform(rows,position,yaw,pitch,roll,scale);
    DrawConstants dc{};
    std::copy_n(rows,12,dc.rows);
        if(p.kit>=4 && p.sub.part>=220 && p.sub.part<=223) {
            // Madame N's iris as a geared mechanism (assets/physics/iris_mechanism.bphys, baked by PhysX):
            // each vane turns about its knuckle by the angle the gear train gives for the director's
            // current iris opening.
            if (const BakedTrack* vane=filmBakedPhysics().find("iris_vane_"+std::to_string(p.sub.part-220))) {
                const BakedPose turn=vane->sample(std::clamp(f.moodIrisAngle,0.f,1.f));
                const float qx=turn.rotation[0],qy=turn.rotation[1],qz=turn.rotation[2],qw=turn.rotation[3];
                const float r[9]={1.f-2.f*(qy*qy+qz*qz),2.f*(qx*qy-qz*qw),2.f*(qx*qz+qy*qw),
                                  2.f*(qx*qy+qz*qw),1.f-2.f*(qx*qx+qz*qz),2.f*(qy*qz-qx*qw),
                                  2.f*(qx*qz-qy*qw),2.f*(qy*qz+qx*qw),1.f-2.f*(qx*qx+qy*qy)};
                const float* pv=turn.position.data();
                // T(pivot) * R * T(-pivot), in the iris's own model space.
                float local[12];
                for (int row=0;row<3;++row) {
                    local[row*4]=r[row*3]; local[row*4+1]=r[row*3+1]; local[row*4+2]=r[row*3+2];
                    local[row*4+3]=pv[row]-(r[row*3]*pv[0]+r[row*3+1]*pv[1]+r[row*3+2]*pv[2]);
                }
                float composed[12];
                composeAffine(dc.rows,local,composed);
                std::copy_n(composed,12,dc.rows);
            }
        }
    std::array<float,12> result{}; std::copy_n(dc.rows,12,result.begin()); return result;
}
// Scoped adapter: exact source Taipei placement and baked damper transform.
std::array<float,12> damperTransform(const FrameContext& f,float time,const BakedPhysics& physics) {
    Part p{}; p.kit=2; p.sub.part=kTaipeiDamperPart;
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
    float x=0,y=0,z=0,yaw=0,pitch=0,roll=0,scale=1;
    auto smoother=[](float v){v=std::clamp(v,0.f,1.f);return v*v*v*(v*(v*6.f-15.f)+10.f);};
    auto filmBakedPhysics=[&]() -> const BakedPhysics& { return physics; };
        if(p.kit==2) {
            scale=.080f;x=18.5f;z=60.0f;
            if(visualMode==ShowVisualMode::FullFilm360s&&time>=335.5f) {
                // Elevate Dawn Bathroom to 18th-floor Taipei penthouse: frame bamboo modules, 88F golden TMD & 508m spire cleanly in picture window
                const float care=smoother((time-335.5f)/6.0f);
                scale=.080f-.016f*care;
                x=18.5f+14.5f*care;
                y=-9.6f*care;
                z=60.0f+6.0f*care;
            }
        }
    const float position[3]={x,y,z}; float rows[12];
    writeModelTransform(rows,position,yaw,pitch,roll,scale);
    DrawConstants dc{}; std::copy_n(rows,12,dc.rows);
        if(p.kit==2 && p.sub.part==kTaipeiDamperPart) {
            // The tuned mass damper on its baked PhysX pendulum (assets/physics/taipei_damper.bphys): a turn
            // about the point where its rods meet the tower, scaled by the motion setting.
            if (const BakedTrack* damper=filmBakedPhysics().find("taipei_damper")) {
                const BakedPose swing=damper->sample(time);
                const float motion=cityFlightMotion(f);
                float q[4]={swing.rotation[0]*motion,swing.rotation[1]*motion,swing.rotation[2]*motion,1.f+(swing.rotation[3]-1.f)*motion};
                const float n=std::sqrt(q[0]*q[0]+q[1]*q[1]+q[2]*q[2]+q[3]*q[3]);
                for (float& c : q) c/=std::max(n,1e-9f);
                const float qx=q[0],qy=q[1],qz=q[2],qw=q[3];
                const float r[9]={1.f-2.f*(qy*qy+qz*qz),2.f*(qx*qy-qz*qw),2.f*(qx*qz+qy*qw),
                                  2.f*(qx*qy+qz*qw),1.f-2.f*(qx*qx+qz*qz),2.f*(qy*qz-qx*qw),
                                  2.f*(qx*qz-qy*qw),2.f*(qy*qz+qx*qw),1.f-2.f*(qx*qx+qy*qy)};
                const float pv[3]={0.f,kDamperPivotY,0.f};
                float local[12];
                for (int row=0;row<3;++row) {
                    local[row*4]=r[row*3]; local[row*4+1]=r[row*3+1]; local[row*4+2]=r[row*3+2];
                    local[row*4+3]=pv[row]-(r[row*3]*pv[0]+r[row*3+1]*pv[1]+r[row*3+2]*pv[2]);
                }
                float composed[12];
                composeAffine(dc.rows,local,composed);
                std::copy_n(composed,12,dc.rows);
            }
        }
    std::array<float,12> result{}; std::copy_n(dc.rows,12,result.begin()); return result;
}
}
