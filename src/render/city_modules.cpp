#include "boo/city_modules.hpp"
#include "boo/wind_banner.hpp"

#include <algorithm>
#include <bit>
#include <cmath>
#include <initializer_list>
#include <limits>
#include <map>
#include <numeric>
#include <tuple>
#include <unordered_map>

namespace boo {
namespace {
using Point = std::array<float, 3>;
using Vec2 = std::array<float, 2>;

uint32_t mixBits(uint32_t x) noexcept {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    return x ^ (x >> 16);
}

Point subtract(Point a, Point b) { return {a[0]-b[0], a[1]-b[1], a[2]-b[2]}; }
Point cross(Point a, Point b) {
    return {a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]};
}
Point unit(Point v) {
    const float length = std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]);
    for (float& component : v) component /= length;
    return v;
}

// Closed four-sided volumes have actual soffits and back faces for reflections.
// Each material gets a contiguous index range, usable by both raster and BLAS.
struct ModuleBuilder {
    struct Surface {
        std::vector<BmeshVertex> vertices;
        std::vector<uint32_t> indices;
    };
    uint32_t part;
    std::map<std::array<uint32_t,4>, Surface> surfaces;
    uint32_t detailTier=0,detailSolid=0;
    Point facadeMeters{};

    void quad(uint32_t mat, Point a, Point b, Point c, Point d) {
        auto& surface = surfaces[{part,mat,detailTier,detailTier ? detailSolid : 0u}];
        const uint32_t first = static_cast<uint32_t>(surface.vertices.size());
        const Point tangent = unit(subtract(b, a));
        const Point normal = unit(cross(subtract(b, a), subtract(c, a)));
        const std::array<Point,4> positions{a,b,c,d};
        auto tileSpan = [&](Point edge) {
            if (facadeMeters[0] == 0.f) return 1.f;
            return std::hypot(edge[0]*facadeMeters[0],edge[1]*facadeMeters[1],edge[2]*facadeMeters[2]);
        };
        const float uSpan = tileSpan(subtract(b,a)), vSpan = tileSpan(subtract(d,a));
        for (size_t i = 0; i < positions.size(); ++i) {
            BmeshVertex vertex{};
            std::copy_n(positions[i].begin(),3,vertex.positionMaterial);
            std::copy_n(normal.begin(),3,vertex.normalPart);
            std::copy_n(tangent.begin(),3,vertex.tangentSign);
            vertex.positionMaterial[3] = static_cast<float>(mat);
            vertex.normalPart[3] = static_cast<float>(part);
            vertex.tangentSign[3] = bitangentSign();
            vertex.uvThicknessRoughness[0] = i == 1 || i == 2 ? uSpan : 0.f;
            vertex.uvThicknessRoughness[1] = i >= 2 ? vSpan : 0.f;
            vertex.uvThicknessRoughness[2] = .015f;
            vertex.uvThicknessRoughness[3] = mat == 2 ? .58f : .29f;
            surface.vertices.push_back(vertex);
        }
        for (uint32_t i : {0u,1u,2u,0u,2u,3u}) surface.indices.push_back(first + i);
    }

    // x/z center, x/z width, height. Offset and taper between stories.
    using Level = std::array<float,5>;
    void loft(uint32_t mat, Level base, Level roof) {
        if(detailTier) ++detailSolid;
        auto ring = [](Level p) {
            const float x=p[0], z=p[1], w=p[2]*.5f, d=p[3]*.5f, y=p[4];
            return std::array<Point,4>{{{x-w,y,z-d},{x-w,y,z+d},{x+w,y,z+d},{x+w,y,z-d}}};
        };
        const auto a = ring(base), b = ring(roof);
        quad(mat,a[3],a[2],a[1],a[0]);
        quad(mat,b[0],b[1],b[2],b[3]);
        for (size_t i=0; i<4; ++i) {
            const size_t j=(i+1)%4;
            quad(mat,a[i],a[j],b[j],b[i]);
        }
    }
    void box(uint32_t mat, float x, float z, float w, float d, float bottom, float top) {
        loft(mat,{x,z,w,d,bottom},{x,z,w,d,top});
    }
    // The normal maps' green channel points towards falling v. Parts 60 to 62 keep +1: the rooms behind
    // their windows stand on the same bitangent, and their glass takes almost nothing from the map.
    float bitangentSign() const { return part >= 60u && part <= 62u ? 1.f : -1.f; }
    void tri(uint32_t mat, Point a, Point b, Point c) {
        auto& surface = surfaces[{part,mat,detailTier,detailTier ? detailSolid : 0u}];
        const uint32_t first = static_cast<uint32_t>(surface.vertices.size());
        const Point tangent = unit(subtract(b, a));
        const Point normal = unit(cross(subtract(b, a), subtract(c, a)));
        // Texture coordinates in metres in the triangle's own plane.
        const float metres = facadeMeters[0] == 0.f ? 1.f : facadeMeters[0];
        const Point ab = subtract(b, a), ac = subtract(c, a);
        const float abLength = std::sqrt(ab[0]*ab[0]+ab[1]*ab[1]+ab[2]*ab[2]);
        const float along = ac[0]*tangent[0]+ac[1]*tangent[1]+ac[2]*tangent[2];
        const Point rest{ac[0]-tangent[0]*along, ac[1]-tangent[1]*along, ac[2]-tangent[2]*along};
        const std::array<std::array<float,2>,3> uv{{{0.f,0.f},{abLength*metres,0.f},
            {along*metres,std::sqrt(rest[0]*rest[0]+rest[1]*rest[1]+rest[2]*rest[2])*metres}}};
        const std::array<Point,3> positions{a,b,c};
        for (size_t i = 0; i < 3; ++i) {
            BmeshVertex vertex{};
            std::copy_n(positions[i].begin(),3,vertex.positionMaterial);
            std::copy_n(normal.begin(),3,vertex.normalPart);
            std::copy_n(tangent.begin(),3,vertex.tangentSign);
            vertex.positionMaterial[3] = static_cast<float>(mat);
            vertex.normalPart[3] = static_cast<float>(part);
            vertex.tangentSign[3] = bitangentSign();
            vertex.uvThicknessRoughness[0] = uv[i][0];
            vertex.uvThicknessRoughness[1] = uv[i][1];
            vertex.uvThicknessRoughness[2] = .015f;
            vertex.uvThicknessRoughness[3] = .6f;
            surface.vertices.push_back(vertex);
        }
        for (uint32_t i : {0u,1u,2u}) surface.indices.push_back(first + i);
    }
    // A faceted ellipsoid (a crown of leaves, a shrub). Each vertex's radius varies a little with the
    // seed, so neighbouring crowns differ and the outline is not a perfect ball.
    void blob(uint32_t mat, Point c, Point r, uint32_t segments, uint32_t rings, uint32_t seed, float jitter) {
        if(detailTier) ++detailSolid;
        constexpr float pi = 3.14159265f;
        // Shade the crown as one rounded mass: every corner takes the ellipsoid's own normal, so the
        // facets show only in the outline.
        auto roundLast = [&](size_t corners) {
            auto& vertices = surfaces[{part,mat,detailTier,detailTier ? detailSolid : 0u}].vertices;
            for (size_t i = vertices.size()-corners; i < vertices.size(); ++i) {
                BmeshVertex& v = vertices[i];
                const Point n = unit({(v.positionMaterial[0]-c[0])/(r[0]*r[0]), (v.positionMaterial[1]-c[1])/(r[1]*r[1]),
                                      (v.positionMaterial[2]-c[2])/(r[2]*r[2])});
                const float along = n[0]*v.tangentSign[0]+n[1]*v.tangentSign[1]+n[2]*v.tangentSign[2];
                const Point t = unit({v.tangentSign[0]-n[0]*along, v.tangentSign[1]-n[1]*along, v.tangentSign[2]-n[2]*along});
                std::copy_n(n.begin(),3,v.normalPart);
                std::copy_n(t.begin(),3,v.tangentSign);
            }
        };
        auto wobble = [&](uint32_t k) {
            return 1.f + jitter*(float(mixBits(seed*0x9e3779b9u + k)&1023u)/1023.f - .5f);
        };
        std::vector<Point> grid(size_t(rings-1)*segments);
        for (uint32_t k = 1; k < rings; ++k) {
            const float polar = pi*float(k)/float(rings);
            for (uint32_t j = 0; j < segments; ++j) {
                // Azimuth decreases, the winding the loft uses, so every face points outward.
                const float azimuth = -2.f*pi*(float(j)+.5f*float(k&1u))/float(segments);
                const float w = wobble(k*64u+j);
                grid[size_t(k-1)*segments+j] = {c[0]+r[0]*std::sin(polar)*std::cos(azimuth)*w,
                    c[1]+r[1]*std::cos(polar)*(.94f+.06f*w), c[2]+r[2]*std::sin(polar)*std::sin(azimuth)*w};
            }
        }
        const Point top{c[0],c[1]+r[1]*(.96f+.08f*wobble(5u)),c[2]}, bottom{c[0],c[1]-r[1]*.85f,c[2]};
        for (uint32_t j = 0; j < segments; ++j) {
            const uint32_t n = (j+1)%segments;
            tri(mat,grid[j],grid[n],top);
            roundLast(3);
            for (uint32_t k = 0; k + 2 < rings; ++k) {
                const Point* upper = &grid[size_t(k)*segments];
                const Point* lower = &grid[size_t(k+1)*segments];
                quad(mat,lower[j],lower[n],upper[n],upper[j]);
                roundLast(4);
            }
            const Point* last = &grid[size_t(rings-2)*segments];
            tri(mat,last[n],last[j],bottom);
            roundLast(3);
        }
    }
    void tank(uint32_t mat,float x,float z,float w,float d,float bottom,float top) {
        if(detailTier) ++detailSolid;
        constexpr std::array<Vec2,8> outline{{{-.21f,-.5f},{-.5f,-.21f},{-.5f,.21f},{-.21f,.5f},
                                              {.21f,.5f},{.5f,.21f},{.5f,-.21f},{.21f,-.5f}}};
        std::array<Point,8> lo,hi;
        for(size_t i=0;i<8;++i) {
            lo[i]={x+w*outline[i][0],bottom,z+d*outline[i][1]};
            hi[i]={lo[i][0],top,lo[i][2]};
        }
        for(size_t i=0;i<8;++i) quad(mat,lo[i],lo[(i+1)%8],hi[(i+1)%8],hi[i]);
        for(const auto& q : std::array<std::array<int,4>,3>{{{0,1,2,3},{0,3,4,7},{4,5,6,7}}}) {
            quad(mat,hi[q[0]],hi[q[1]],hi[q[2]],hi[q[3]]);
            quad(mat,lo[q[3]],lo[q[2]],lo[q[1]],lo[q[0]]);
        }
    }
    Bmesh finish() const {
        Bmesh mesh;
        mesh.bounds = {1.e20f,1.e20f,1.e20f,-1.e20f,-1.e20f,-1.e20f};
        for (const auto& [key,surface] : surfaces) {
            const auto base = static_cast<uint32_t>(mesh.vertices.size());
            mesh.submeshes.push_back({static_cast<uint32_t>(mesh.indices.size()),
                static_cast<uint32_t>(surface.indices.size()),key[1],key[0] | (key[2]<<16),base,
                static_cast<uint32_t>(surface.vertices.size())});
            for (const auto& v : surface.vertices) {
                for (size_t axis=0; axis<3; ++axis) {
                    mesh.bounds[axis] = std::min(mesh.bounds[axis],v.positionMaterial[axis]);
                    mesh.bounds[axis+3] = std::max(mesh.bounds[axis+3],v.positionMaterial[axis]);
                }
                mesh.vertices.push_back(v);
            }
            for (const auto index : surface.indices) mesh.indices.push_back(base + index);
        }
        return mesh;
    }
};

// Fixed-size, street-facing bays. The shell is recessed behind the ground-floor
// arcade so the supporting columns and daylight under the occupied floor read
// in silhouette. These dimensions are baked into the UVs as metres.
constexpr uint32_t kWalkup = 5, kShop = 6;
constexpr float kFrontage = 8.4f, kPlotDepth = 17.4f;
float streetHeight(uint32_t style) { return style == kWalkup ? 16.4f : 10.f; }

Bmesh streetFront(uint32_t style, uint32_t lod) {
    ModuleBuilder b{62u,{}};
    const float height=streetHeight(style);
    b.facadeMeters={kFrontage,height,kPlotDepth};
    auto block=[&](uint32_t mat,float x,float z,float w,float depth,float y0,float y1) {
        b.box(mat,x/kFrontage,z/kPlotDepth,w/kFrontage,depth/kPlotDepth,y0/height,y1/height);
    };
    constexpr float front=-kPlotDepth/2, inner=front+3.64f, back=kPlotDepth/2;
    // A corner bay at each side supports the slab. The shop glazing sits 3.64 m
    // behind the front edge, with 3.33 m clear to the underside of the soffit.
    block(13,0,(inner+back)*.5f,kFrontage-.12f,back-inner,0,3.60f);
    for(float x:{-3.92f,0.f,3.92f}) block(2,x,front+.37f,.38f,.42f,0,3.34f);
    block(28,0,0,kFrontage,kPlotDepth,3.33f,3.62f);
    const uint32_t skin=style==kWalkup ? 28u : 24u;
    block(13,0,.85f,kFrontage-.18f,kPlotDepth-1.76f,3.60f,height);
    for (int i=0; i<(style==kWalkup ? 4 : 2); ++i) {
        const float floor=3.60f+i*3.20f;
        block(skin,0,front+.73f,kFrontage-.12f,1.46f,floor,floor+.25f);
        for(float x:{-3.9f,3.9f}) block(skin,x,front+.91f,.36f,1.28f,floor+.24f,floor+3.17f);
        // Balcony aprons and corner returns, with room to see into the recess.
        block(skin,-1.92f,front+.16f,3.62f,.22f,floor+.24f,floor+1.02f);
    }
    block(skin,0,.02f,kFrontage,kPlotDepth-.04f,height-.13f,height+.18f);
    if (style==kWalkup) {
        block(24,1.50f,3.5f,3.2f,3.8f,height+.18f,height+1.72f);
        b.tank(11,-1.7f/kFrontage,3.6f/kPlotDepth,1.7f/kFrontage,1.8f/kPlotDepth,
               (height+.18f)/height,(height+1.50f)/height);
    } else {
        // The contemporary shop row has an open roof stair and a stepped sign
        // parapet. Keep the ornamental historic Dihua frontage out of Xinyi.
        block(skin,0,front+.36f,5.6f,.56f,height+.18f,height+.64f);
        block(skin,0,front+.36f,3.0f,.56f,height+.64f,height+.99f);
    }
    if(lod<2) {
        b.detailTier=2;
        block(15,.92f,inner-.07f,4.4f,.12f,2.28f,2.88f);
        block(11,3.14f,front+.39f,.74f,.52f,3.65f,4.73f);
    }
    if(lod==0) {
        b.detailTier=1;
        for(int floor=0;floor<(style==kWalkup ? 4 : 2);++floor) {
            const float y=3.60f+3.20f*floor;
            for(float x:{.25f,1.26f,2.27f}) block(11,x,front+.88f,.04f,.10f,y+.85f,y+2.78f);
            block(11,-2.45f,front+.87f,1.15f,.62f,y+1.04f,y+1.66f);
        }
    }
    return b.finish();
}

// Major changes in profile persist in all three LODs. Only the finer projections
// disappear, so a direct seek across a threshold gives the same skyline silhouette.
Bmesh makeModule(uint32_t kit, uint32_t style, uint32_t glazing, uint32_t lod) {
    if (kit==2 && (style==kWalkup || style==kShop)) return streetFront(style,lod);
    ModuleBuilder b{kit==1 ? 60u : 61u, {}};
    const uint32_t trim = kit==1 ? (style==1 ? 6u : 16u) : 15u;
    if (style == 9) {
        // A folded clerestory sits over each pair of beams on the existing
        // elevated platform. The open front looks directly onto the guideway.
        for(int bay=0;bay<5;++bay) {
            const float x=-.4f+.2f*bay;
            b.box(11,x,.44f,.016f,.07f,0,.60f);
            b.loft(11,{x,.41f,.017f,.07f,.08f},{x+.055f,-.32f,.017f,.07f,.60f});
            const Point a{x-.095f,.56f,-.47f},c{x+.095f,1.0f,.48f};
            const Point p{x+.095f,.94f,-.47f},q{x-.095f,.62f,.48f};
            const auto above=[](Point v) {v[1]+=.055f;return v;};
            b.quad(11,a,p,c,q); b.quad(11,above(q),above(c),above(p),above(a));
            for(const auto& edge:std::array<std::array<Point,2>,4>{{{a,p},{p,c},{c,q},{q,a}}})
                b.quad(11,edge[1],edge[0],above(edge[0]),above(edge[1]));
            b.box(15,x+.09f,0,.012f,.86f,.62f,.93f);
        }
        return b.finish();
    } else if (style == 4) {
        // Ground extension under the outlying blocks of the original compact set.
        b.box(2,0,0,1,1,0,1);
        return b.finish();
    } else if (style == 7) {
        if(kit==2) {
            // An inhabited service stair and a pair of steel water cisterns on
            // the shared roof. The tank profiles survive the distant skyline.
            b.box(2,0,0,.80f,.77f,0,.16f);
            b.box(glazing,-.22f,.08f,.31f,.58f,.14f,.78f);
            b.box(2,-.22f,.08f,.35f,.61f,.77f,.84f);
            b.tank(11,.16f,-.14f,.24f,.28f,.15f,.62f);
            b.tank(11,.18f,.19f,.23f,.26f,.15f,.51f);
        } else {
            // Open transfer truss tying together two high-rise cores. Sky and
            // neighboring towers remain visible through the top of the frame.
            for(float x:{-.29f,.29f}) {
                b.loft(glazing,{x,-.02f,.24f,.74f,0},{x,.08f,.18f,.57f,1});
            }
            b.box(glazing,0,.08f,.76f,.57f,.74f,.97f);
            b.box(trim,0,-.21f,.74f,.035f,.73f,.78f);
        }
    } else if (style == 8) {
        if(kit==2) {
            // Narrow parapet blades and a shadowed mechanical floor below a
            // warm top slab distinguish commercial offices from the walk-ups.
            b.box(glazing,0,0,.76f,.71f,0,.34f);
            for(float x:{-.30f,-.11f,.11f,.30f})
                b.loft(11,{x,.02f,.07f,.62f,.33f},{x,.11f,.065f,.38f,1.02f});
            b.box(trim,0,.11f,.72f,.40f,.91f,.97f);
        } else {
            // Sloped plant screens step towards the bay in three distinct fins.
            for(int i=0;i<3;++i) {
                const float x=-.26f+.26f*i, top=.62f+.18f*i;
                b.loft(glazing,{x,0,.24f,.80f,0},{x,.16f,.20f,.42f,top});
                b.box(11,x,.16f,.21f,.43f,top,top+.035f);
            }
        }
    } else if (style == 3) {
        // A raised mechanical lantern. The open middle retains sky between the fins.
        b.box(glazing,0,.09f,.86f,.62f,0,.43f);
        b.loft(glazing,{-.29f,.03f,.24f,.64f,.40f},{-.29f,.12f,.16f,.46f,1});
        b.loft(glazing,{.29f,.03f,.24f,.64f,.40f},{.29f,.12f,.16f,.46f,.81f});
        b.box(trim,-.29f,.12f,.17f,.47f,.94f,1.01f);
        b.box(trim,.29f,.12f,.17f,.47f,.75f,.82f);
        b.detailTier=2;
        if(lod<2) b.box(11,0,.09f,.44f,.22f,.54f,.60f);
    } else if (kit == 1 && style == 0) {
        // Two slender offices share a trading podium and an occupied sky lobby.
        b.box(glazing,0,0,.96f,.96f,0,.27f);
        b.loft(glazing,{-.24f,0,.42f,.82f,.26f},{-.27f,.08f,.32f,.72f,1.15f});
        b.loft(glazing,{.24f,.02f,.41f,.86f,.26f},{.26f,.12f,.32f,.62f,.96f});
        b.box(glazing,0,.09f,.39f,.49f,.65f,.73f);
        b.box(trim,0,.09f,.40f,.50f,.65f,.664f);
        b.box(trim,-.27f,.08f,.33f,.73f,1.13f,1.151f);
        b.detailTier=2;
        if(lod<2) b.box(11,0,.10f,.37f,.36f,.45f,.48f);
    } else if (kit == 1 && style == 1) {
        // Tapered, offset waterfront sail with a rising ridge.
        b.loft(glazing,{0,0,1,1,0},{-.04f,.02f,.94f,.89f,.57f});
        b.loft(glazing,{-.04f,.02f,.94f,.89f,.57f},{.09f,.07f,.62f,.74f,.91f});
        b.loft(glazing,{.09f,.07f,.62f,.74f,.91f},{.24f,.08f,.24f,.55f,1.17f});
        b.loft(trim,{.382f,-.012f,.024f,.61f,.90f},{.365f,.08f,.020f,.53f,1.17f});
        b.detailTier=2;
        if(lod<2) b.box(11,-.04f,.02f,.95f,.90f,.565f,.58f);
    } else if (kit == 2 && style == 0) {
        // Staggered apartment wings and a rooftop service core.
        b.box(glazing,0,0,.99f,.98f,0,.38f);
        b.box(glazing,-.20f,.025f,.57f,.89f,.375f,1.025f);
        b.box(glazing,.261f,.10f,.35f,.65f,.375f,.76f);
        b.box(trim,-.20f,.025f,.59f,.91f,1.012f,1.027f);
        b.box(2,-.26f,.16f,.23f,.27f,1.025f,1.10f);
        for(int floor=0; floor<=8; floor+=(1<<lod)) {
            b.detailTier=(floor%4==0) ? 0u : (floor%2==0 ? 2u : 1u);
            const float y=.43f+.52f*(float(floor)/8.f);
            b.box(2,-.20f,-.362f,.59f,.17f,y,y+.012f);
        }
    } else if (kit == 2 && style == 1) {
        // Narrow service spine beside setback offices with a rooftop lantern.
        b.loft(glazing,{0,0,.98f,.98f,0},{0,0,.98f,.98f,.61f});
        b.box(glazing,-.05f,.03f,.80f,.82f,.605f,.88f);
        b.box(glazing,-.07f,.09f,.63f,.65f,.875f,1.025f);
        b.box(2,.28f,.25f,.22f,.25f,.59f,1.08f);
        b.box(trim,-.07f,.09f,.64f,.66f,1.012f,1.029f);
        b.detailTier=2;
        if(lod<2) b.box(11,-.05f,.03f,.82f,.84f,.859f,.878f);
    } else {
        // A sequence of terraces gives the glass top a directional silhouette.
        b.box(glazing,0,0,.98f,.98f,0,.48f);
        b.box(glazing,.035f,.065f,.88f,.79f,.476f,.74f);
        b.box(glazing,.07f,.13f,.75f,.60f,.738f,.94f);
        b.box(glazing,.12f,.19f,.54f,.43f,.937f,1.06f);
        b.box(trim,.07f,.13f,.77f,.62f,.923f,.941f);
        b.detailTier=2;
        if(lod<2) b.box(2,.035f,.065f,.90f,.82f,.723f,.741f);
    }
    if(lod < 2 && style < 3) {
        // Lit shopfronts and lobbies round the foot of every tower, so the street level glows at night.
        b.detailTier=0;
        b.box(15,0,0,1.004f,1.004f,.004f,.033f);
    }
    if(lod == 0 && style < 3) {
        b.detailTier=1;
        // Recessed ground-floor arcade behind street columns and a shade canopy.
        b.box(2,0,-.48f,.99f,.14f,.115f,.133f);
        for(int i=0;i<5;++i) b.box(11,-.44f+.22f*float(i),-.527f,.032f,.034f,0,.115f);
    }
    return b.finish();
}

// ---- Street furniture (module part 63) and rooftop sets (part 64) ----
// A tree, lamp or planter is one mesh in as few materials as possible, so each costs one instance:
// the shader tells a tree's bark from its leaves, and a lamp's pole from its lit head, by height in
// the module (see streetFurniture in m2_mesh.hlsl). Modules are authored in proportion inside a unit
// cube and placed with a uniform scale in metres.
constexpr uint32_t kFurniturePart = 63, kRooftopPart = 64, kGrovePart = 65;
constexpr uint32_t kTreeRound = 20, kTreeTall = 21, kStreetLamp = 22, kPlanter = 23;
constexpr uint32_t kRoofPlant = 24, kRoofGarden = 25, kRoofSign = 26;
constexpr uint32_t kGroveA = 27, kGroveC = 29;
bool isRooftopStyle(uint32_t style) { return style >= kRoofPlant && style <= kRoofSign; }
bool isGroveStyle(uint32_t style) { return style >= kGroveA && style <= kGroveC; }

// A grove: five to seven trees of mixed size in a 24 m patch, one instance for the lot. Crowns in the
// foliage material, trunks in material 38, which the shader turns to bark for this part.
Bmesh makeGrove(uint32_t style, uint32_t lod) {
    ModuleBuilder b{kGrovePart,{}};
    b.facadeMeters = {24.f,24.f,24.f};
    const uint32_t variant = style-kGroveA, trees = 5+variant;
    for (uint32_t i = 0; i < trees; ++i) {
        const uint32_t h = mixBits(variant*97u+i*31u+7u);
        auto random = [&](uint32_t channel) { return float(mixBits(h+channel)&1023u)/1023.f; };
        const float angle = 6.2831853f*(float(i)+.35f*random(1))/float(trees);
        const float distance = i == 0 ? .04f : .20f+.16f*random(2);
        const float x = std::cos(angle)*distance, z = std::sin(angle)*distance;
        const float size = .82f+.36f*random(3);
        const float crownY = .25f*size, crownR = .13f*size;
        // Trunks only close up: from 120 m they hide under the crowns, and each material is an instance.
        if (lod == 0) b.loft(38,{x,z,.022f*size,.022f*size,0},{x,z,.014f*size,.014f*size,crownY});
        if (lod == 2 && (i & 1u)) continue;            // far away: half the crowns, a little larger
        const float grow = lod == 2 ? 1.3f : 1.f;
        b.blob(10,{x,crownY+.02f,z},{crownR*grow,crownR*.82f*grow,crownR*grow},
               lod == 0 ? 7u : (lod == 1 ? 6u : 5u),lod == 0 ? 4u : 3u,h,.24f);
    }
    return b.finish();
}

Bmesh makeStreetFurniture(uint32_t style, uint32_t lod) {
    ModuleBuilder b{kFurniturePart,{}};
    constexpr uint32_t segments[3]{9,7,5}, rings[3]{5,4,3};
    if (style == kTreeRound || style == kTreeTall) {
        // Taipei's street trees (camphor, Indian almond, Taiwan ash): a short trunk under a broad crown,
        // or a narrower, taller crown. Bark is everything below 0.30 of the height.
        b.facadeMeters = {10.f,10.f,10.f};
        const bool tall = style == kTreeTall;
        b.loft(10,{0,0,.05f,.05f,0},{0,0,.032f,.032f,.40f});
        if (!tall && lod == 0) {
            b.loft(10,{0,0,.03f,.03f,.30f},{.10f,.06f,.018f,.018f,.48f});
            b.loft(10,{0,0,.03f,.03f,.30f},{-.09f,-.07f,.018f,.018f,.46f});
        }
        if (tall) {
            b.blob(10,{0,.55f,0},{.25f,.25f,.25f},segments[lod],rings[lod],11u,.22f);
            if (lod < 2) b.blob(10,{.02f,.79f,-.01f},{.19f,.19f,.19f},segments[lod],rings[lod],23u,.22f);
        } else {
            b.blob(10,{0,.64f,0},{.37f,.29f,.37f},segments[lod],rings[lod],5u,.24f);
            if (lod < 2) b.blob(10,{.15f,.73f,-.08f},{.23f,.20f,.23f},segments[lod]-1,rings[lod],17u,.22f);
            if (lod == 0) b.blob(10,{-.14f,.71f,.11f},{.24f,.19f,.24f},segments[lod]-1,rings[lod],29u,.22f);
        }
    } else if (style == kStreetLamp) {
        // An 8 m pole with a short arm. Only the luminaire, above 0.90 of the height, glows.
        b.facadeMeters = {8.f,8.f,8.f};
        b.box(16,0,0,.024f,.024f,0,.885f);
        b.box(16,.07f,0,.15f,.016f,.858f,.882f);
        b.box(16,.16f,0,.13f,.05f,.905f,.95f);
    } else {
        // A stone planter with a shrub, set along the arcades.
        b.facadeMeters = {2.4f,2.4f,2.4f};
        b.box(39,0,0,.92f,.92f,0,.34f);
        b.blob(10,{0,.59f,0},{.40f,.26f,.40f},segments[lod],rings[lod],41u,.25f);
    }
    return b.finish();
}

// What stands on a flat roof: a stair hut always, then plant (tank, condensers, a mast), a garden
// (planters and a pergola) or a lit blade sign. Authored for a 12 m square roof patch.
Bmesh makeRooftop(uint32_t style, uint32_t lod) {
    ModuleBuilder b{kRooftopPart,{}};
    b.facadeMeters = {12.f,12.f,12.f};
    b.box(2,-.30f,.28f,.26f,.22f,0,.26f);
    b.box(2,-.30f,.28f,.29f,.25f,.26f,.285f);
    if (style == kRoofPlant) {
        b.tank(11,.26f,.22f,.22f,.22f,0,.30f);
        if (lod < 2) for (int i = 0; i < 3; ++i) b.box(11,-.06f+.16f*float(i),-.28f,.12f,.14f,0,.09f);
        if (lod == 0) b.box(0,.36f,-.34f,.016f,.016f,0,.92f);
    } else if (style == kRoofGarden) {
        constexpr std::array<std::array<float,2>,4> beds{{{.10f,-.20f},{.30f,-.06f},{.14f,.16f},{-.12f,-.26f}}};
        for (size_t i = 0; i < beds.size(); ++i) {
            if (lod == 2 && i > 1) break;
            b.box(39,beds[i][0],beds[i][1],.17f,.17f,0,.06f);
            b.blob(10,{beds[i][0],.12f,beds[i][1]},{.11f,.08f,.11f},lod == 0 ? 7u : 5u,3u,uint32_t(53+i),.3f);
        }
        if (lod < 2) {
            for (float x : {-.05f,.35f}) for (float z : {.05f,.40f}) b.box(0,x,z,.02f,.02f,0,.24f);
            b.box(0,.15f,.225f,.44f,.39f,.24f,.255f);
        }
    } else {
        for (float x : {-.18f,.18f}) b.box(0,x,.30f,.022f,.022f,0,.36f);
        b.box(6,0,.30f,.46f,.026f,.17f,.40f);
        if (lod < 2) for (int i = 0; i < 2; ++i) b.box(11,.05f+.18f*float(i),-.26f,.13f,.15f,0,.10f);
    }
    return b.finish();
}

// The highest flat roof of each generated tower profile, in the module's unit frame: centre x and z,
// size along x and z, and the roof's height. Clutter and crowns stand on it. Sails have no flat roof.
struct RoofPatch { float x, z, width, depth, top; bool flat; };
RoofPatch towerRoof(uint32_t kit, uint32_t style) {
    if (kit == 2 && style == 0) return {-.20f,-.19f,.55f,.44f,1.027f,true};
    if (kit == 2 && style == 1) return {-.07f,.09f,.60f,.60f,1.029f,true};
    if (kit == 1 && style == 0) return {-.27f,.08f,.30f,.70f,1.151f,true};
    if (kit == 1 && style == 1) return {0,0,0,0,0,false};
    return {.12f,.19f,.52f,.42f,1.06f,true};
}

// The BMESH exporter splits vertices at UV seams and flat normals. Group connected
// triangles by their shared *positions* before measuring a building's footprint.
struct PointHash {
    size_t operator()(const Point& p) const noexcept {
        size_t hash=0;
        for(float v:p) hash=hash*131u+std::hash<float>{}(v);
        return hash;
    }
};
struct Shell {
    std::vector<uint32_t> faces;
    std::vector<Point> points;
};
std::vector<Shell> connectedShells(const Bmesh& mesh,const BmeshSubmesh& sub) {
    const uint32_t count = sub.indexCount / 3;
    std::vector<uint32_t> parent(count);
    std::iota(parent.begin(), parent.end(),0u);
    auto root = [&](uint32_t n) {
        while(n!=parent[n]) { parent[n]=parent[parent[n]]; n=parent[n]; }
        return n;
    };
    std::unordered_map<Point,uint32_t,PointHash> owners;
    owners.reserve(count);
    for(uint32_t t=0;t<count;++t) {
        for(uint32_t j=0;j<3;++j) {
            const float* v=mesh.vertices[mesh.indices[sub.firstIndex+3*t+j]].positionMaterial;
            auto [it,inserted]=owners.try_emplace({v[0],v[1],v[2]},t);
            if(!inserted) parent[root(t)]=root(it->second);
        }
    }
    std::vector<Shell> shells;
    std::vector<uint32_t> shellAtRoot(count,UINT32_MAX);
    for(uint32_t t=0;t<count;++t) {
        auto& index=shellAtRoot[root(t)];
        if(index==UINT32_MAX) {index=static_cast<uint32_t>(shells.size());shells.emplace_back();}
        shells[index].faces.push_back(t);
    }
    for(const auto& [point,t]:owners) shells[shellAtRoot[root(t)]].points.push_back(point);
    return shells;
}
struct Footprint {
    float x=0,z=0,width=0,depth=0,cosine=1,sine=0;
};

// All supported caps are small convex footprints. Their minimum-area oriented
// rectangle has a side parallel to a hull edge. Test each pair and keep the most
// nearly east-facing basis on ties. Sorted points make that choice reproducible.
Footprint fitFootprint(std::vector<Vec2> p) {
    std::sort(p.begin(),p.end());
    p.erase(std::unique(p.begin(),p.end()),p.end());
    Footprint best{};
    if(p.size()<3 || p.size()>48) return best;
    float bestArea=std::numeric_limits<float>::max();
    for(size_t i=0;i<p.size();++i) for(size_t j=i+1;j<p.size();++j) {
        const float dx=p[j][0]-p[i][0],dz=p[j][1]-p[i][1];
        const float len=std::hypot(dx,dz);
        if(len<.0001f) continue;
        float c=dx/len,s=dz/len;
        if(std::abs(s)>std::abs(c)) {const float t=c;c=-s;s=t;}
        if(c<0) {c=-c;s=-s;}
        float u0=1.e20f,u1=-1.e20f,v0=u0,v1=u1;
        for(const auto& v:p) {
            const float u=c*v[0]+s*v[1], w=-s*v[0]+c*v[1];
            u0=std::min(u0,u);u1=std::max(u1,u);v0=std::min(v0,w);v1=std::max(v1,w);
        }
        const float area=(u1-u0)*(v1-v0);
        if(area<bestArea*.99999f || (std::abs(area-bestArea)<=area*.00001f && std::abs(s)<std::abs(best.sine))) {
            const float u=(u1+u0)*.5f,v=(v1+v0)*.5f;
            best={c*u-s*v,s*u+c*v,u1-u0,v1-v0,c,s};
            bestArea=area;
        }
    }
    return best;
}
struct Site {
    Footprint plot;
    float bottom,height;
    uint32_t part,material,style,seed;
};

void addXinyiStreetFronts(std::vector<Site>& sites) {
    struct Row { float x, z; unsigned bays; bool facesNorth; };
    // The original podiums start north of Z=21.8. The rows occupy their own
    // parcels on either side of the Z=18.5 avenue, with a passage at each end.
    // The short western row stays beyond the edge of the orchid terrace.
    constexpr Row rows[]={{-3.3f,20.65f,9,false}, {8.85f,20.65f,8,false},
                          {-3.3f,16.24f,8,true}, {-3.3f,34.05f,4,true},
                          {19.45f,34.05f,7,true}, {-12.3f,7.6f,5,false}};
    constexpr float scale=.08f;
    for(const auto& row:rows) {
        for(unsigned bay=0;bay<row.bays;++bay) {
            const float x=row.x+.75f*bay;
            const uint32_t seed=mixBits(static_cast<uint32_t>(std::lround((x+64.f)*100.f))^
                                        mixBits(static_cast<uint32_t>(std::lround(row.z*100.f))));
            const uint32_t style=seed%3u ? kWalkup : kShop;
            Footprint plot{(x-18.5f)/scale,(row.z-60.f)/scale,kFrontage,kPlotDepth,
                           row.facesNorth ? -1.f : 1.f,0.f};
            sites.push_back({plot,.01f/scale,streetHeight(style),2,13,style,seed});
        }
    }
}

// A furniture or rooftop module at a point in kit coordinates, turned by yaw and scaled uniformly.
struct FreePlacement { uint32_t style, part, seed; float x, y, z, yaw, scale; };

// Rooftops: each generated tower with a flat roof gets either a crown (the same feature profiles the
// surveyed buildings carry) or a set of roof clutter, so the skyline is not a field of identical tops.
void addRooftops(const std::vector<Site>& sites, uint32_t kit, std::vector<Site>& crowns,
                 std::vector<FreePlacement>& out) {
    const float scale = kit == 2 ? .08f : 1.f;           // kit units -> world units
    const float kitPerMetre = kit == 2 ? 1.f : .08f;     // kit units per metre
    for (const Site& site : sites) {
        if (site.style >= 3) continue;                    // towers only, not arcades, crowns or plates
        const RoofPatch roof = towerRoof(kit, site.style);
        if (!roof.flat) continue;
        const auto& p = site.plot;
        // The roof patch in kit coordinates, by the same transform as the tower's placement.
        const float lx = roof.x*p.width, lz = roof.z*p.depth;
        const float cx = p.x + lx*p.cosine - lz*p.sine, cz = p.z + lx*p.sine + lz*p.cosine;
        const float top = site.bottom + roof.top*site.height;
        const float w = roof.width*p.width, d = roof.depth*p.depth;
        const uint32_t pick = mixBits(site.seed ^ 0x5bd1e995u);
        if (pick % 10u < 3u && site.height >= 18.f*kitPerMetre) {
            constexpr uint32_t profiles[]{3,7,8};
            const float rise = std::clamp(.23f*site.height, 6.f*kitPerMetre, 5.5f/scale);
            crowns.push_back({{cx,cz,w*.92f,d*.92f,p.cosine,p.sine},top-.002f*site.height,rise,
                              kRooftopPart,site.material,profiles[(pick>>4)%3u],pick});
        } else {
            const float metres = std::clamp(std::min(w,d)/kitPerMetre*.75f,9.f,28.f);
            const float yaw = std::atan2(p.sine,p.cosine)+1.5707963f*float((pick>>6)&3u);
            out.push_back({kRoofPlant+(pick>>9)%3u,kRooftopPart,pick,cx,top,cz,yaw,metres*kitPerMetre});
        }
    }
}

// Street trees and lamps along the mapped Taipei roads. The road ribbons (parts 7 and 8, material 1,
// tools/taipei_city_mesh.py) carry U = metres along the road / 35 and V = metres across / 35. Each kerb
// is walked at a steady spacing: a tree stands about 2 m onto the pavement, and every third spot a lamp
// at the kerb. An occupancy grid of road surfaces and buildings keeps them out of junctions and walls,
// and nothing is placed beside an elevated road. Planters line the Xinyi arcades below the terrace.
void plantStreets(const Bmesh& mesh, const std::vector<Site>& sites, std::vector<FreePlacement>& out) {
    // Only near what the film looks at: round the sanctuary terrace and round Taipei 101 (kit metres).
    constexpr std::array<Vec2,2> centres{{{-231.f,-710.f},{0.f,0.f}}};
    constexpr float reach = 900.f, cell = 1.f, groundCell = 8.f;
    constexpr float x0 = -231.f-reach, x1 = reach, z0 = -710.f-reach, z1 = reach;
    const int nx = int((x1-x0)/cell)+1, nz = int((z1-z0)/cell)+1;
    const int gx = int((x1-x0)/groundCell)+1, gz = int((z1-z0)/groundCell)+1;
    constexpr uint8_t kRoad = 1, kBuilt = 2;
    std::vector<uint8_t> grid(size_t(nx)*size_t(nz), 0);
    std::vector<float> groundHeight(size_t(gx)*size_t(gz), 0.f);
    auto edge = [](Vec2 a, Vec2 b, Vec2 p) { return (b[0]-a[0])*(p[1]-a[1])-(b[1]-a[1])*(p[0]-a[0]); };
    // Visits each cell whose centre lies in the triangle, with its barycentric weights.
    auto raster = [&](Vec2 a, Vec2 b, Vec2 c, float size, int cols, int rows, auto&& visit) {
        const float area = edge(a,b,c);
        if (std::abs(area) < 1e-6f) return;
        const int i0 = std::max(0,int(std::floor((std::min({a[0],b[0],c[0]})-x0)/size)));
        const int i1 = std::min(cols-1,int(std::floor((std::max({a[0],b[0],c[0]})-x0)/size)));
        const int j0 = std::max(0,int(std::floor((std::min({a[1],b[1],c[1]})-z0)/size)));
        const int j1 = std::min(rows-1,int(std::floor((std::max({a[1],b[1],c[1]})-z0)/size)));
        for (int j = j0; j <= j1; ++j) for (int i = i0; i <= i1; ++i) {
            const Vec2 p{x0+(float(i)+.5f)*size, z0+(float(j)+.5f)*size};
            const float w0 = edge(b,c,p)/area, w1 = edge(c,a,p)/area, w2 = edge(a,b,p)/area;
            if (w0 >= 0.f && w1 >= 0.f && w2 >= 0.f) visit(size_t(j)*size_t(cols)+size_t(i), w0, w1, w2);
        }
    };
    auto position = [&](uint32_t index) {
        const float* v = mesh.vertices[index].positionMaterial;
        return Point{v[0],v[1],v[2]};
    };
    // Ground: the surveyed relief (part 6, material 19), never below the plain at 0 m.
    for (const auto& sub : mesh.submeshes) {
        if (sub.part != 6 || sub.material != 19) continue;
        for (uint32_t t = 0; t+2 < sub.indexCount; t += 3) {
            const Point a = position(mesh.indices[sub.firstIndex+t]);
            const Point b = position(mesh.indices[sub.firstIndex+t+1]);
            const Point c = position(mesh.indices[sub.firstIndex+t+2]);
            raster({a[0],a[2]},{b[0],b[2]},{c[0],c[2]},groundCell,gx,gz,[&](size_t k,float w0,float w1,float w2) {
                groundHeight[k] = std::max(groundHeight[k], w0*a[1]+w1*b[1]+w2*c[1]);
            });
        }
    }
    auto ground = [&](float x, float z) {
        const int i = std::clamp(int((x-x0)/groundCell),0,gx-1), j = std::clamp(int((z-z0)/groundCell),0,gz-1);
        return groundHeight[size_t(j)*size_t(gx)+size_t(i)];
    };
    // Occupancy: road surfaces, roofs of the surveyed buildings, and every generated plot.
    for (const auto& sub : mesh.submeshes) {
        const bool road = (sub.part == 7 || sub.part == 8) && sub.material == 1;
        const bool water = sub.material == 7;
        const bool built = sub.part <= 5 || water;
        if (!road && !built) continue;
        for (uint32_t t = 0; t+2 < sub.indexCount; t += 3) {
            const Point a = position(mesh.indices[sub.firstIndex+t]);
            const Point b = position(mesh.indices[sub.firstIndex+t+1]);
            const Point c = position(mesh.indices[sub.firstIndex+t+2]);
            const Point n = cross(subtract(b,a),subtract(c,a));
            const float len = std::sqrt(n[0]*n[0]+n[1]*n[1]+n[2]*n[2]);
            if (len < 1e-8f || std::abs(n[1]) < .7f*len) continue;
            if (built && !water && (a[1]+b[1]+c[1])/3.f < ground((a[0]+b[0]+c[0])/3.f,(a[2]+b[2]+c[2])/3.f)+1.5f) continue;
            const uint8_t bit = road ? kRoad : kBuilt;
            raster({a[0],a[2]},{b[0],b[2]},{c[0],c[2]},cell,nx,nz,[&](size_t k,float,float,float) { grid[k] |= bit; });
        }
    }
    for (const Site& site : sites) {
        const auto& p = site.plot;
        const float hw = .5f*p.width, hd = .5f*p.depth;
        std::array<Vec2,4> corner;
        for (int k = 0; k < 4; ++k) {
            const float u = (k == 1 || k == 2) ? hw : -hw, v = k >= 2 ? hd : -hd;
            corner[k] = {p.x+u*p.cosine-v*p.sine, p.z+u*p.sine+v*p.cosine};
        }
        for (const auto& t : {std::array<int,3>{0,1,2}, std::array<int,3>{0,2,3}})
            raster(corner[t[0]],corner[t[1]],corner[t[2]],cell,nx,nz,[&](size_t k,float,float,float) { grid[k] |= kBuilt; });
    }
    auto occupied = [&](float x, float z, int roadRadius, int builtRadius) {
        const int i = int(std::floor((x-x0)/cell)), j = int(std::floor((z-z0)/cell));
        const int r = std::max(roadRadius,builtRadius);
        for (int dj = -r; dj <= r; ++dj) for (int di = -r; di <= r; ++di) {
            const int ii = i+di, jj = j+dj;
            if (ii < 0 || jj < 0 || ii >= nx || jj >= nz) return true;
            const uint8_t bits = grid[size_t(jj)*size_t(nx)+size_t(ii)];
            const int far = std::max(std::abs(di),std::abs(dj));
            if (((bits & kRoad) && far <= roadRadius) || ((bits & kBuilt) && far <= builtRadius)) return true;
        }
        return false;
    };
    // One tree or lamp per 4 m cell, so crossing kerbs at a junction do not stack them.
    const int tx = nx/4+1, tz = nz/4+1;
    std::vector<uint8_t> taken(size_t(tx)*size_t(tz), 0);
    auto claim = [&](float x, float z) {
        const size_t k = size_t(std::clamp(int((z-z0)/4.f),0,tz-1))*size_t(tx)+size_t(std::clamp(int((x-x0)/4.f),0,tx-1));
        if (taken[k]) return false;
        taken[k] = 1;
        return true;
    };

    // Planters on the pavement in front of each Xinyi arcade bay.
    for (const Site& site : sites) {
        if (site.style != kWalkup && site.style != kShop) continue;
        const auto& p = site.plot;
        const float lx = (site.seed & 1u) ? 1.96f : -1.96f, lz = -(.5f*kPlotDepth+1.3f);
        const float px = p.x+lx*p.cosine-lz*p.sine, pz = p.z+lx*p.sine+lz*p.cosine;
        if (occupied(px,pz,0,0)) continue;
        out.push_back({kPlanter,kFurniturePart,site.seed,px,site.bottom,pz,std::atan2(p.sine,p.cosine),2.4f});
    }

    constexpr float spacing = 10.f, metresPerUv = 35.f;
    for (const auto& sub : mesh.submeshes) {
        if ((sub.part != 7 && sub.part != 8) || sub.material != 1) continue;
        for (uint32_t t = 0; t+2 < sub.indexCount; t += 3) {
            std::array<const BmeshVertex*,3> v{};
            for (int k = 0; k < 3; ++k) v[k] = &mesh.vertices[mesh.indices[sub.firstIndex+t+uint32_t(k)]];
            const Point a0 = position(mesh.indices[sub.firstIndex+t]);
            const Point n = cross(subtract(position(mesh.indices[sub.firstIndex+t+1]),a0),
                                  subtract(position(mesh.indices[sub.firstIndex+t+2]),a0));
            const float len = std::sqrt(n[0]*n[0]+n[1]*n[1]+n[2]*n[2]);
            if (len < 1e-8f || n[1] < .9f*len) continue;          // the road's top surface only
            for (int e = 0; e < 3; ++e) {
                // A kerb is the edge whose two ends share V; the third vertex is across the road.
                const BmeshVertex& a = *v[e];
                const BmeshVertex& b = *v[(e+1)%3];
                const BmeshVertex& o = *v[(e+2)%3];
                const float va = a.uvThicknessRoughness[1], vb = b.uvThicknessRoughness[1], vo = o.uvThicknessRoughness[1];
                if (std::abs(va-vb) > 1e-4f) continue;
                const float width = std::abs(va-vo)*metresPerUv;
                if (width < 9.f || width > 40.f) continue;        // no lanes, service roads or expressways
                const Point A{a.positionMaterial[0],a.positionMaterial[1],a.positionMaterial[2]};
                const Point B{b.positionMaterial[0],b.positionMaterial[1],b.positionMaterial[2]};
                const Point O{o.positionMaterial[0],o.positionMaterial[1],o.positionMaterial[2]};
                const float length = std::hypot(B[0]-A[0],B[2]-A[2]);
                if (length < .5f) continue;
                float ua = a.uvThicknessRoughness[0]*metresPerUv, ub = b.uvThicknessRoughness[0]*metresPerUv;
                if (std::abs(std::abs(ub-ua)-length) > .25f*length+1.f) { ua = 0.f; ub = length; }
                const Vec2 along{(B[0]-A[0])/length,(B[2]-A[2])/length};
                Vec2 outward{-along[1],along[0]};
                if ((O[0]-A[0])*outward[0]+(O[2]-A[2])*outward[1] > 0.f) outward = {-outward[0],-outward[1]};
                const float lo = std::min(ua,ub), hi = std::max(ua,ub);
                for (float d = std::ceil(lo/spacing)*spacing; d < hi; d += spacing) {
                    const float s = (d-ua)/(ub-ua);
                    const float kx = A[0]+(B[0]-A[0])*s, ky = A[1]+(B[1]-A[1])*s, kz = A[2]+(B[2]-A[2])*s;
                    if (std::hypot(kx-centres[0][0],kz-centres[0][1]) > reach &&
                        std::hypot(kx-centres[1][0],kz-centres[1][1]) > reach) continue;
                    if (ky > ground(kx,kz)+2.5f) continue;     // an elevated road
                    const uint32_t seed = mixBits(uint32_t(std::lround(kx*4.f))^mixBits(uint32_t(std::lround(kz*4.f))+911u));
                    const bool lamp = uint32_t(std::lround(d/spacing))%3u == 0u;
                    const float offset = lamp ? .8f : 1.8f+.5f*float(seed&255u)/255.f;
                    const float px = kx+outward[0]*offset, pz = kz+outward[1]*offset;
                    if (lamp ? occupied(px,pz,0,1) : occupied(px,pz,1,2)) continue;
                    if (!claim(px,pz)) continue;
                    if (lamp) {
                        // The arm reaches out over the road.
                        out.push_back({kStreetLamp,kFurniturePart,seed,px,ky-.05f,pz,std::atan2(-outward[1],-outward[0]),8.f});
                    } else {
                        const float height = 7.5f+4.f*float((seed>>8)&255u)/255.f;
                        const uint32_t style = (seed>>16)%4u == 0u ? kTreeTall : kTreeRound;
                        out.push_back({style,kFurniturePart,seed,px,ky-.05f,pz,6.2831853f*float((seed>>20)&1023u)/1024.f,height});
                    }
                }
            }
        }
    }

    // Groves fill the open ground between the blocks, as Xinyi's pocket parks and green strips do: on a
    // jittered 26 m lattice, wherever a patch is clear of roads, buildings and water. A slow noise field
    // sets their density, so the open ground breaks into parks, scattered trees and bare plazas, and they
    // thin out towards the edge of the planted area instead of stopping at a line.
    auto lattice = [](int i, int j) { return float(mixBits(uint32_t(i)*92837111u ^ uint32_t(j)*689287499u ^ 0x2545f491u)&1023u)/1023.f; };
    auto parkland = [&](float x, float z) {
        const float u = x/170.f, v = z/170.f;
        const int i = int(std::floor(u)), j = int(std::floor(v));
        float fu = u-float(i), fv = v-float(j);
        fu = fu*fu*(3.f-2.f*fu); fv = fv*fv*(3.f-2.f*fv);
        const float n = (lattice(i,j)*(1.f-fu)+lattice(i+1,j)*fu)*(1.f-fv)+(lattice(i,j+1)*(1.f-fu)+lattice(i+1,j+1)*fu)*fv;
        return std::clamp((n-.18f)*1.7f,0.f,1.f);
    };
    for (float gz0 = z0+13.f; gz0 < z1-13.f; gz0 += 26.f) {
        for (float gx0 = x0+13.f; gx0 < x1-13.f; gx0 += 26.f) {
            const uint32_t seed = mixBits(uint32_t(std::lround(gx0))*73856093u ^ uint32_t(std::lround(gz0))*19349663u);
            const float px = gx0+12.f*(float((seed>>4)&255u)/255.f-.5f), pz = gz0+12.f*(float((seed>>12)&255u)/255.f-.5f);
            const float nearest = std::min(std::hypot(px-centres[0][0],pz-centres[0][1]),
                                           std::hypot(px-centres[1][0],pz-centres[1][1]));
            if (nearest > reach) continue;
            const float edgeFade = std::clamp((reach-nearest)/260.f,0.f,1.f);
            if (float(seed&1023u)/1023.f >= parkland(px,pz)*edgeFade) continue;
            if (occupied(px,pz,9,6)) continue;
            const float metres = 20.f+8.f*float((seed>>20)&255u)/255.f;
            out.push_back({kGroveA+(seed>>28)%3u,kGrovePart,seed,px,ground(px,pz)-.05f,pz,
                           6.2831853f*float((seed>>8)&1023u)/1024.f,metres});
        }
    }
}

void addLegacyDistricts(std::vector<Site>& sites,uint32_t kit) {
    const bool taipei=kit==2;
    const float scale=taipei ? .08f : 1.f;
    const float originX=taipei ? 18.5f : 0.f,originZ=taipei ? 60.f : 0.f;
    const float north=taipei ? 207.f : 158.f;
    const float east=taipei ? 165.f : 135.f;
    auto addSite=[&](float x,float z,float width,float depth,float y,float height,
                     float yaw,uint32_t style,uint32_t mat,uint32_t seed) {
        Footprint p{(x-originX)/scale,(z-originZ)/scale,width/scale,depth/scale,std::cos(yaw),std::sin(yaw)};
        sites.push_back({p,y/scale,height/scale,x<0 ? 3u : 4u,mat,style,seed});
    };
    addSite(0,(north+580.f)*.5f,1150.f,580.f-north,-2.1f,1.f,0,4,2,0);
    for(float side:{-1.f,1.f})
        addSite(side*(east+575.f)*.5f,(north-75.f)*.5f,575.f-east,north+75.f,-2.1f,1.f,0,4,2,0);

    // Clip against the full bounds of the original set. The slight skew across
    // rows leaves street channels, with concentrations of taller buildings off axis.
    constexpr float pitch=23.f;
    for(int row=-2;row<=24;++row) for(int col=-24;col<=24;++col) {
        const float x=pitch*(float(col)+.24f*float(row&1));
        const float z=pitch*float(row);
        if(z<north+pitch*.5f && std::abs(x)<east+pitch*.5f) continue;
        if(std::abs(x)>std::min(545.f,205.f+std::max(z,0.f)*.76f)) continue;
        const uint32_t seed=mixBits(kit*7919u ^ mixBits(uint32_t(row+17)) ^ mixBits(uint32_t(col+31)*379u));
        auto noise=[&](uint32_t channel) {return float(mixBits(seed+channel)&65535u)/65535.f;};
        if(noise(1)<.16f) continue;
        const float az=std::max(z,0.f);
        const float lane=std::sin(x*.021f+az*.013f);
        const float district=std::max(0.f,std::cos(x*.021f-az*.018f))*
            std::max(0.f,std::cos(az*.027f+float(kit)));
        float height=(9.f+22.f*district+12.f*noise(5)+.04f*az)*(0.72f+.60f*noise(6));
        if(taipei && std::abs(x-18.5f-az*.22f)<30.f) height*=.55f;
        const float width=9.f+8.f*noise(7),depth=9.f+8.f*noise(8);
        const uint32_t glazing[]={5,13,14};
        addSite(x+(noise(2)-.5f)*3.f,z+lane*2.f,width,depth,-1.10f,height,
                (noise(3)-.5f)*.20f,seed%3u,glazing[mixBits(seed+4)%3u],seed);
    }
}
} // namespace

namespace {
constexpr float dockX=kParcelDockPosition[0], dockZ=kParcelDockPosition[2], dockTop=3.55f;
constexpr float parcelHalfHeight=.22f;

float deliveryEase(float t, float start, float end) noexcept {
    const float u=std::clamp((t-start)/(end-start),0.f,1.f);
    return u*u*(3.f-2.f*u);
}
} // namespace

namespace {
// The middle and upper Shenzhen landings line up with the tower's skybridges.
constexpr std::array<float,4> kGalleryStops{.18f,12.70f,25.36f,12.70f};
constexpr std::array<float,4> kQuayStops{.45f,12.05f,20.30f,12.05f};
}

float cityLiftTravel(bool observatory, float routeSeconds, float motionScale) noexcept {
    const auto& stops=observatory?kGalleryStops:kQuayStops;
    const float clock=std::max(routeSeconds,0.f)*std::clamp(motionScale,0.f,1.f)
                      +(observatory?3.65f:5.5f);
    const float cycle=std::fmod(clock,40.f);
    const auto step=std::min(static_cast<unsigned>(cycle/10.f),3u);
    const float t=std::clamp((cycle-10.f*float(step)-2.f)/7.4f,0.f,1.f);
    return std::lerp(stops[step],stops[(step+1)%stops.size()],t*t*t*(t*(t*6.f-15.f)+10.f));
}

Bmesh buildCityLift(uint32_t part) {
    ModuleBuilder b{part,{}};
    const bool gallery=part==kObservatoryLiftShaft || part==kObservatoryLiftCab;
    const uint32_t trim=gallery?8u:11u, light=gallery?15u:6u;
    if (part==kObservatoryLiftShaft || part==kWaterfrontLiftRails) {
        const auto& stops=gallery?kGalleryStops:kQuayStops;
        const float head=stops[2]+4.15f;
        for (float side:{-1.f,1.f}) {
            b.box(11,side*1.65f,.83f,.12f,.16f,0.f,head);
            b.box(38,side*1.65f,.84f,.22f,.10f,0.f,head);
            if (gallery) {
                b.box(11,side*1.65f,.83f,.38f,.42f,-.55f,0.f);
                b.box(11,side*1.65f,.83f,.22f,.27f,head,30.90f);
            }
        }
        // Leave a clear view through the gallery curtain wall. Short horizontal
        // brackets anchor the exterior rails to the tower at each landing.
        for (unsigned i=0;i<3;++i) {
            const float y=stops[i];
            b.box(11,0.f,1.24f,3.66f,.89f,y-.13f,y+.04f);
            for (float side:{-1.f,1.f}) {
                b.box(trim,side*1.76f,.30f,.14f,1.91f,y-.14f,y+.06f);
                b.box(light,side*1.76f,-.66f,.23f,.09f,y+.18f,y+.38f);
            }
        }
        b.box(11,0.f,.41f,3.67f,2.1f,head-.32f,head);
        b.box(trim,0.f,.40f,2.36f,.93f,head,head+.20f);
    } else {
        // Low-iron windows show the handrails, bench and two riders. The lit
        // lintel gives the moving cab a distinct silhouette at skyline scale.
        b.tank(11,0.f,0.f,3.06f,2.16f,0.f,.26f);
        b.tank(trim,0.f,0.f,3.14f,2.22f,.25f,.38f);
        b.box(38,0.f,.91f,2.86f,.14f,.36f,3.10f);
        b.box(15,0.f,.82f,2.48f,.05f,.95f,2.77f);
        b.box(11,0.f,.72f,2.62f,.34f,.56f,.73f);
        for (float side:{-1.f,1.f}) {
            b.box(trim,side*1.43f,0.f,.11f,1.95f,.36f,.50f);
            b.box(40,side*1.40f,-.02f,.033f,1.72f,.50f,2.94f);
            b.box(trim,side*1.40f,-.91f,.11f,.12f,.36f,3.13f);
            b.box(11,side*1.39f,-.03f,.09f,1.75f,1.26f,1.32f);
            b.box(40,side*.694f,-.93f,1.32f,.034f,.48f,2.93f);
            const float x=side*.64f, height=side<0?1.94f:2.09f;
            b.tank(38,x,.13f,.49f,.35f,.38f,height-.39f);
            b.tank(38,x,.12f,.30f,.29f,height-.38f,height-.08f);
        }
        b.box(11,0.f,-.957f,.045f,.041f,.42f,3.00f);
        b.tank(trim,0.f,0.f,3.20f,2.25f,2.98f,3.22f);
        b.box(light,0.f,-1.09f,2.42f,.045f,3.01f,3.12f);
    }
    return b.finish();
}

// "Last Light" (include/boo/wind_banner.hpp): the bronze mast and yard, and the silk banner they carry.
// Built in world coordinates. The cloth's texture coordinates are its grid coordinates, u along its
// length from the yard and v across, which is how the renderer maps it onto the baked cloth.
Bmesh buildWindBanner(uint32_t part) {
    ModuleBuilder b{part,{}};
    if (part==kBannerMast) {
        const float x=kBannerMastBase[0], z=kBannerMastBase[2];
        b.tank(38,x,z,.12f,.12f,kBannerMastBase[1],kBannerMastTop);           // the mast
        b.tank(8,x,z,.26f,.26f,kBannerMastBase[1],kBannerMastBase[1]+.10f);  // a brass collar at its foot
        b.tank(8,x,z,.16f,.16f,kBannerMastTop,kBannerMastTop+.05f);          // and a finial cap
        // A square-section bar between two points.
        auto bar=[&](uint32_t mat, Point a, Point c, float half) {
            const Point along=unit(subtract(c,a));
            const Point side=unit(cross(along,Point{0.f,1.f,0.f}));
            const Point up=cross(side,along);
            auto at=[&](const Point& o, float s1, float s2) {
                return Point{o[0]+side[0]*s1+up[0]*s2, o[1]+side[1]*s1+up[1]*s2, o[2]+side[2]*s1+up[2]*s2};
            };
            const std::array<std::array<float,2>,4> corners{{{-half,-half},{half,-half},{half,half},{-half,half}}};
            for (size_t i=0;i<4;++i) {
                const auto& p0=corners[i]; const auto& p1=corners[(i+1)%4];
                b.quad(mat,at(a,p0[0],p0[1]),at(a,p1[0],p1[1]),at(c,p1[0],p1[1]),at(c,p0[0],p0[1]));
            }
            b.quad(mat,at(a,-half,-half),at(a,-half,half),at(a,half,half),at(a,half,-half));
            b.quad(mat,at(c,-half,-half),at(c,half,-half),at(c,half,half),at(c,-half,half));
        };
        const Point top{kBannerTop[0],kBannerTop[1],kBannerTop[2]};
        // The bracket from the mast head out to the yard, then the yard square to the wind.
        bar(38,Point{x,kBannerTop[1],z},top,.025f);
        const float h=.52f*kBannerWidth;
        bar(38,Point{top[0]-kBannerAcross[0]*h,top[1],top[2]-kBannerAcross[2]*h},
               Point{top[0]+kBannerAcross[0]*h,top[1],top[2]+kBannerAcross[2]*h},.02f);
        return b.finish();
    }
    // The banner: a two-sided sheet, 81 by 13 vertices a side, its faces 1.2 mm apart.
    auto& surface=b.surfaces[{part,kBannerClothMaterial,0u,0u}];
    const Point across{kBannerAcross[0],kBannerAcross[1],kBannerAcross[2]};
    const Point normal=unit(cross(across,Point{0.f,-1.f,0.f})); // faces downwind
    constexpr int nu=kBannerSimU, nv=kBannerSimV;
    for (int side=0; side<2; ++side) {
        const float sign=side ? -1.f : 1.f;
        const auto first=static_cast<uint32_t>(surface.vertices.size());
        for (int i=0;i<nu;++i)
            for (int j=0;j<nv;++j) {
                const float u=float(i)/float(nu-1), v=float(j)/float(nv-1);
                const auto pos=bannerRestPoint(u,v);
                BmeshVertex vertex{};
                for (int axis=0;axis<3;++axis) {
                    vertex.positionMaterial[axis]=pos[size_t(axis)]+sign*.0006f*normal[size_t(axis)];
                    vertex.normalPart[axis]=sign*normal[size_t(axis)];
                    vertex.tangentSign[axis]=across[size_t(axis)];
                }
                vertex.positionMaterial[3]=float(kBannerClothMaterial);
                vertex.normalPart[3]=float(part);
                vertex.tangentSign[3]=sign;
                vertex.uvThicknessRoughness[0]=u;
                vertex.uvThicknessRoughness[1]=v;
                vertex.uvThicknessRoughness[2]=.0012f;
                vertex.uvThicknessRoughness[3]=.45f;
                surface.vertices.push_back(vertex);
            }
        for (int i=1;i<nu;++i)
            for (int j=1;j<nv;++j) {
                const uint32_t a=first+uint32_t((i-1)*nv+(j-1)), c=first+uint32_t(i*nv+(j-1)), d=first+uint32_t(i*nv+j), e=first+uint32_t((i-1)*nv+j);
                if (side) { for (uint32_t k : {a,c,d,a,d,e}) surface.indices.push_back(k); }
                else      { for (uint32_t k : {a,d,c,a,e,d}) surface.indices.push_back(k); }
            }
    }
    return b.finish();
}

Bmesh buildParcelHardware(uint32_t part) {
    ModuleBuilder b{part,{}};
    if (part==kParcelCase) {
        // Reusable seed case. A pair of pale cinch straps encloses the colored shell.
        b.tank(26,0,0,.72f,.54f,-parcelHalfHeight,parcelHalfHeight);
        for(float x:{-.22f,.22f}) b.box(28,x,0,.055f,.55f,-.221f,.224f);
        b.box(11,0,0,.73f,.55f,.11f,.14f);
        b.box(15,0,-.274f,.19f,.012f,-.04f,.075f);
        b.box(11,0,0,.13f,.07f,.22f,.26f);
    } else if (part==kParcelLine) {
        // Unit length paid out from the belly. The lower end meets the case latch.
        b.box(28,0,0,.019f,.019f,-1.f,0.f);
    } else {
        // Fixed depot mounted on the sanctuary's north parapet.
        b.box(11,0,0,.78f,.31f,2.79f,2.86f);
        b.tank(11,0,0,.32f,.29f,2.86f,3.46f);
        b.tank(24,0,0,1.01f,.75f,3.46f,dockTop);
        for(float x:{-.46f,.46f}) b.box(16,x,0,.045f,.52f,dockTop,dockTop+.016f);
    }
    return b.finish();
}

std::array<float,3> sanctuaryCourierPosition(float filmTime,float motionScale,float* heading) noexcept {
    const float a=(filmTime-170.f)*(6.28318531f/45.f)*motionScale;
    if(heading) *heading=std::atan2(6.5f*std::sin(a),-3.5f*std::cos(a));
    const float hold=deliveryEase(filmTime,163.f,169.f)*(1.f-deliveryEase(filmTime,177.f,182.f));
    return {std::lerp(10.5f-6.5f*std::cos(a),dockX,hold),
            std::lerp(6.85f+.20f*motionScale*std::sin(a),6.25f,hold),
            std::lerp(8.1f-3.5f*std::sin(a),dockZ,hold)};
}

ParcelPose sanctuaryParcelPose(float filmTime, float motionScale) noexcept {
    float heading=0.f;
    const auto drone=sanctuaryCourierPosition(filmTime,motionScale,&heading);
    const float mount=drone[1]-.12f;
    const float rest=dockTop+parcelHalfHeight;
    const float lower=deliveryEase(filmTime,169.f,173.5f);
    const float caseY=std::lerp(mount-.36f,rest,lower);
    const bool landed=filmTime>=173.5f;
    const float payout=std::max(.018f,mount-caseY-.26f);
    const float takeup=1.f-deliveryEase(filmTime,174.3f,177.f);
    // Align the case with the dock before lowering, then leave it on the platform.
    const float caseYaw=std::lerp(heading,0.f,deliveryEase(filmTime,163.f,169.f));
    return {{landed?dockX:drone[0],caseY,landed?dockZ:drone[2]},
            {drone[0],mount,drone[2]},std::max(.018f,payout*takeup),caseYaw};
}

Bmesh buildCityAircraft(uint32_t part) {
    ModuleBuilder b{part,{}};
    // Forward is +Z. Both vehicles use closed hulls so the navigation lights
    // and silhouettes also appear in reflective glass and hardware shadows.
    if (part==kSkyPlane || part==kShenzhenRelay) {
        // Fuselage cross-sections taper to the radome and the tail cone.
        const std::array<std::array<float,3>,6> sections{{
            {-2.8f,.045f,.055f},{-2.f,.20f,.20f},{-.8f,.31f,.29f},
            {1.35f,.31f,.29f},{2.05f,.25f,.22f},{2.52f,.035f,.035f}}};
        for(size_t i=1;i<sections.size();++i) {
            auto point=[&](size_t slice,int k) -> Point {
                const auto& s=sections[slice];
                const float angle=float(k%8)*.78539816f;
                return {s[1]*std::cos(angle),s[2]*std::sin(angle),s[0]};
            };
            for(int k=0;k<8;++k)
                b.quad(28,point(i-1,k),point(i-1,k+1),point(i,k+1),point(i,k));
            for(const auto& q : std::array<std::array<int,4>,3>{{{0,1,2,3},{0,3,4,7},{4,5,6,7}}}) {
                if(i==1) b.quad(28,point(0,q[3]),point(0,q[2]),point(0,q[1]),point(0,q[0]));
                if(i+1==sections.size()) b.quad(28,point(i,q[0]),point(i,q[1]),point(i,q[2]),point(i,q[3]));
            }
        }
        auto foil=[&](std::array<Point,4> top) {
            auto bottom=top;
            for(auto& p:bottom)p[1]-=.055f;
            b.quad(28,top[0],top[1],top[2],top[3]);
            b.quad(11,bottom[3],bottom[2],bottom[1],bottom[0]);
            for(int k=0;k<4;++k)b.quad(11,top[k],bottom[k],bottom[(k+1)%4],top[(k+1)%4]);
            if (part==kShenzhenRelay) {
                // Inlaid stripes follow the sweep on both wing surfaces.
                auto stripe = [&](int edge, float chord, float offset) {
                    Point p{};
                    for (int axis=0;axis<3;++axis)
                        p[axis]=std::lerp(top[edge][axis],top[3-edge][axis],chord);
                    p[1]+=offset;
                    return p;
                };
                b.quad(15,stripe(0,.16f,.008f),stripe(1,.16f,.008f),
                          stripe(1,.30f,.008f),stripe(0,.30f,.008f));
                b.quad(15,stripe(0,.30f,-.063f),stripe(1,.30f,-.063f),
                          stripe(1,.16f,-.063f),stripe(0,.16f,-.063f));
            }
        };
        for(float side:{-1.f,1.f}) {
            std::array<Point,4> wing{{{side*.23f,0,.60f},{side*2.9f,.15f,-.65f},
                                     {side*2.93f,.15f,-.98f},{side*.23f,0,-.53f}}};
            std::array<Point,4> tail{{{side*.12f,.18f,-1.72f},{side*1.10f,.23f,-2.26f},
                                     {side*1.1f,.23f,-2.48f},{side*.12f,.18f,-2.24f}}};
            if(side<0.f){std::reverse(wing.begin(),wing.end());std::reverse(tail.begin(),tail.end());}
            foil(wing);foil(tail);
            b.tank(11,side*1.02f,-.02f,.34f,.75f,-.32f,-.08f);
            b.box(side<0.f?16u:6u,side*2.91f,-.81f,.13f,.29f,.095f,.17f);
            // Narrow cabin windows distinguish the airliner in dusk profile.
            for(int seat=0;seat<9;++seat)
                b.box(15,side*.285f,-.68f+float(seat)*.235f,.038f,.10f,.055f,.14f);
            b.box(11,side*.21f,1.78f,.09f,.38f,.11f,.18f);
        }
        b.loft(28,{0,-1.96f,.12f,1.05f,.12f},{0,-2.42f,.07f,.42f,.96f});
        b.box(15,0,2.13f,.22f,.16f,-.13f,-.07f);
        if (part==kShenzhenRelay) {
            // A pale transport and a smaller brass survey jet read against the bay
            // as two distinct silhouettes. Their shared pose keeps the hanging line attached.
            for (float side : {-1.f,1.f}) {
                b.tank(28,side*1.72f,-.28f,.30f,.77f,-.32f,-.08f);
                b.box(15,side*.30f,-.24f,.025f,1.80f,-.06f,-.032f);
            }
            // The survey jet has a cropped delta wing and a bubble canopy.
            b.part=kShenzhenRelayReceiver;
            constexpr float cx = .58f, cy = -.80f, cz = -6.45f;
            b.loft(8,{cx,cz,.30f,2.66f,cy-.14f},{cx,cz+.13f,.39f,2.98f,cy+.03f});
            b.loft(8,{cx,cz+.13f,.39f,2.98f,cy+.03f},{cx,cz-.07f,.19f,1.85f,cy+.24f});
            b.tank(12,cx,cz+.39f,.31f,1.10f,cy+.20f,cy+.36f);
            b.loft(8,{cx,cz-1.02f,.09f,.71f,cy+.14f},{cx,cz-1.34f,.07f,.32f,cy+.70f});
            for (float side : {-1.f,1.f}) {
                std::array<Point,4> delta{{{cx+side*.12f,cy,cz+.63f},{cx+side*1.91f,cy+.12f,cz-.80f},
                                           {cx+side*1.87f,cy+.12f,cz-1.07f},{cx+side*.12f,cy,cz-.86f}}};
                if (side<0.f) std::reverse(delta.begin(),delta.end());
                foil(delta);
                b.box(15,cx+side*1.88f,cz-.97f,.09f,.15f,cy+.11f,cy+.16f);
                b.tank(11,cx+side*.41f,cz-.48f,.23f,1.18f,cy-.23f,cy-.06f);
            }
            // A sagging striped tube catches the light as the paired silhouettes bank.
            b.part=kShenzhenRelayHose;
            const Point anchor{.10f,-.14f,-1.67f}, nose{cx,cy+.035f,cz+1.58f};
            std::array<Point,8> previous{};
            for (int j=0; j<=16; ++j) {
                const float t=float(j)/16.f;
                Point at{};
                for (int k=0;k<3;++k) at[k]=anchor[k]+t*(nose[k]-anchor[k]);
                at[1]-=.63f*4.f*t*(1.f-t);
                std::array<Point,8> next{};
                for (int k=0;k<8;++k) {
                    const float angle=k*.78539816f;
                    next[k]={at[0]+.064f*std::cos(angle),at[1]+.064f*std::sin(angle),at[2]};
                }
                if (j) for (int k=0;k<8;++k)
                    b.quad(j%4==0 ? 15u : 28u,previous[k],next[k],next[(k+1)%8],previous[(k+1)%8]);
                previous=next;
            }
        }
    } else {
        b.tank(11,0,0,.55f,1.12f,-.15f,.16f);
        b.loft(28,{0,.01f,.52f,.95f,.13f},{0,-.08f,.36f,.68f,.26f});
        b.box(15,0,.52f,.26f,.08f,-.09f,.02f);
        for(float z:{-.40f,.40f}) {
            b.box(11,0,z,1.52f,.13f,-.045f,.045f);
            for(float side:{-1.f,1.f}) {
                const float x=side*.77f, radius=.32f;
                // Guarded lift fans. The open centers read against the sky.
                for(int i=0;i<12;++i) {
                    auto ring=[&](int index,float r,float y) -> Point {
                        const float a=float(index%12)*.52359878f;
                        return {x+r*std::cos(a),y,z+r*std::sin(a)};
                    };
                    b.quad(28,ring(i,radius,.08f),ring(i+1,radius,.08f),
                        ring(i+1,radius,-.055f),ring(i,radius,-.055f));
                    b.quad(11,ring(i,radius,.08f),ring(i,radius-.065f,.08f),
                        ring(i+1,radius-.065f,.08f),ring(i+1,radius,.08f));
                }
                b.box(side<0.f?16u:6u,x+side*.28f,z,.09f,.14f,-.02f,.08f);
            }
        }
    }
    return b.finish();
}

RelayFlyby relayFlyby(float localSeconds,float motionScale) noexcept {
    const float angle=(localSeconds-42.f)*.032f*std::clamp(motionScale,0.f,1.f);
    const float sa=std::sin(angle), ca=std::cos(angle);
    auto ease=[](float value) {
        const float t=std::clamp(value,0.f,1.f);
        return t*t*t*(t*(6.f*t-15.f)+10.f);
    };
    const float cut=ease((localSeconds-33.f)/5.f)*(1.f-ease((localSeconds-48.f)/5.f));
    return {{-17.f+62.f*sa,37.4f+1.4f*sa,46.f+14.f*(1.f-ca)},
            std::atan2(62.f*ca,14.f*sa),-.021f*ca,.12f+.09f*sa,cut};
}

namespace {
// An oval cross section by center and two radial axes. The eight sample points
// keep the leading edge rounded and the underside closed when a wing banks.
struct PlumageSection { Point center, across, up; };

void featherVolume(ModuleBuilder& b, uint32_t mat, std::initializer_list<PlumageSection> sections) {
    constexpr float d=.70710678f;
    constexpr Vec2 octagon[]={{1,0},{d,d},{0,1},{-d,d},{-1,0},{-d,-d},{0,-1},{d,-d}};
    std::array<Point,8> previous{};
    for (auto it=sections.begin(); it!=sections.end(); ++it) {
        std::array<Point,8> ring{};
        for (size_t k=0; k<ring.size(); ++k)
            for (size_t axis=0; axis<3; ++axis)
                ring[k][axis]=it->center[axis]+octagon[k][0]*it->across[axis]+octagon[k][1]*it->up[axis];
        if (it!=sections.begin()) {
            for (size_t k=0; k<ring.size(); ++k) {
                const size_t j=(k+1)%ring.size();
                b.quad(mat,previous[k],previous[j],ring[j],ring[k]);
            }
        }
        if (it==sections.begin() || it+1==sections.end()) {
            auto cap=ring;
            if (it==sections.begin()) std::reverse(cap.begin(),cap.end());
            b.quad(mat,cap[0],cap[1],cap[2],cap[3]);
            b.quad(mat,cap[0],cap[3],cap[4],cap[7]);
            b.quad(mat,cap[4],cap[5],cap[6],cap[7]);
        }
        previous=ring;
    }
}

// Station along a body pointing down +Z. Sections can rise or shift sideways
// for the folded neck, hooked bill and diverging tail of the two species.
PlumageSection birdSection(float z,float y,float width,float depth,float x=0.f) {
    return {{x,y,z},{width,0,0},{0,depth,0}};
}

void birdWing(ModuleBuilder& b,uint32_t bodyPart,CityBirdSpecies species,bool left) {
    const bool egret=species==CityBirdSpecies::Egret;
    const bool rounded=species!=CityBirdSpecies::BlackKite;
    const float side=left ? -1.f : 1.f;
    auto station=[side](float x,float y,float z,float chord,float thickness) -> PlumageSection {
        return {{side*x,y,z},{0,0,-side*chord},{0,thickness,0}};
    };
    const uint32_t mat=egret ? 33u : 26u;
    b.part=bodyPart+(left ? 1u : 2u);
    featherVolume(b,mat,{
        station(.045f,0,-.018f,.12f,.037f),
        station(.16f,.013f,-.015f,.17f,.038f),
        station(.30f,.028f,rounded ? -.023f : .008f,rounded ? .185f : .153f,.032f),
        station(.435f,.023f,rounded ? -.015f : .030f,.143f,.025f),
        station(kBirdWristX+.015f,.002f,.012f,.108f,.018f)});

    b.part=bodyPart+(left ? 3u : 4u);
    featherVolume(b,mat,{
        station(kBirdWristX-.029f,0,.013f,.114f,.020f),
        station(.60f,.004f,.014f,.107f,.018f),
        station(.675f,.008f,rounded ? -.010f : -.001f,.071f,.014f),
        station(.714f,.010f,-.017f,.022f,.007f)});
    // Primaries spread like fingers on a kite. The egret has a rounder hand:
    // its broad overlapping vanes show short notches when seen against the sky.
    for (int i=0;i<5;++i) {
        const float u=float(i)*.25f;
        const float rootX=.68f-.096f*u;
        const float rootZ=.034f-.116f*u;
        const float tipX=rounded ? .783f+.083f*std::sin(2.85f*u)-.024f*u
                               : .829f+.013f*std::sin(4.0f*u)-.118f*u;
        const float tipZ=rounded ? .020f-.182f*u : .029f-.249f*u;
        const float vane=rounded ? .027f : .021f;
        featherVolume(b,rounded ? mat : 37u,{
            station(rootX,.004f,rootZ,vane,.010f),
            station(rootX+.54f*(tipX-rootX),.014f+.010f*u,rootZ+.40f*(tipZ-rootZ),vane,.008f),
            station(tipX,.032f-.018f*u,tipZ,.0035f,.003f)});
    }
}
} // namespace

ShanghaiPolicePose shanghaiPolicePose(float riverSeconds, float motionScale) noexcept {
    const float phase = (riverSeconds - 50.f) * .115f * motionScale;
    const float sn = std::sin(phase), cs = std::cos(phase);
    const float bend = 1.f - cs;
    return {{2.f + 50.f * sn, 19.7f + 1.2f * sn + 24.f * bend * bend,
             57.f + 7.f * bend + 2.f * sn},
            std::atan2(50.f * cs, 7.f * sn + 2.f * cs), -.075f * motionScale * cs};
}

Bmesh buildShanghaiPoliceHelicopter() {
    ModuleBuilder b{kShanghaiPoliceCabin,{}};
    constexpr uint32_t white=27, navy=25, canopy=18, carbon=37, alloy=23;
    // +Z is forward. The upper glazing wraps the bulbous nose. Narrow shell
    // stations between the door and windscreen leave actual painted frames.
    struct Station { float z, centerY, width, height; };
    constexpr Station stations[] = {
        {-4.89f,.56f,.16f,.19f},{-3.25f,.48f,.32f,.28f},
        {-2.02f,.24f,.57f,.56f},{-1.37f,.09f,.91f,.85f},
        {-.98f,.05f,1.03f,.94f},{-.89f,.05f,1.04f,.94f},
        {-.03f,.03f,1.07f,.96f},{.06f,.03f,1.07f,.96f},
        {.87f,.00f,1.04f,.90f},{.96f,-.02f,1.02f,.88f},
        {1.54f,-.11f,.90f,.73f},{2.04f,-.25f,.56f,.49f},{2.30f,-.36f,.19f,.23f}
    };
    constexpr Vec2 section[] = {{1,0},{.98f,.43f},{.75f,.84f},{.34f,1},
        {-.34f,1},{-.75f,.84f},{-.98f,.43f},{-1,0},{-.95f,-.42f},
        {-.75f,-.78f},{-.48f,-1},{.48f,-1},{.75f,-.78f},{.95f,-.42f}};
    constexpr size_t sides=std::size(section);
    auto skin=[&](size_t i,size_t j)->Point {
        const auto& s=stations[i]; const auto& p=section[j%sides];
        return {s.width*p[0],s.centerY+s.height*p[1],s.z};
    };
    for(size_t i=0;i+1<std::size(stations);++i) {
        for(size_t j=0;j<sides;++j) {
            const bool upper=j<=6, roof=j>=2 && j<=4;
            const bool door=i==5 || i==7, windscreen=i==9 || i==10;
            const bool glass=upper && ((door && !roof) || (windscreen && j!=3));
            const bool belt=(j==7 || j==13) || (i<4 && (j==0 || j==6));
            b.quad(glass ? canopy : belt ? navy : white,skin(i,j),skin(i,j+1),skin(i+1,j+1),skin(i+1,j));
        }
    }
    for (size_t i : {size_t(0),std::size(stations)-1}) {
        for(size_t j=1;j+2<sides;j+=2) {
            if(i==0) b.quad(white,skin(i,j+2),skin(i,j+1),skin(i,j),skin(i,0));
            else b.quad(white,skin(i,0),skin(i,j),skin(i,j+1),skin(i,j+2));
        }
    }

    // The glazing looks onto the cabin floor, dashboard, and seat backs.
    // Their opaque surfaces also intercept refraction rays from the waterfront.
    b.tank(carbon,0,.08f,1.63f,2.63f,-.50f,-.36f);
    b.loft(carbon,{0,1.21f,1.53f,.36f,-.38f},{0,1.22f,1.57f,.40f,.14f});
    for(float side:{-1.f,1.f}) {
        for(float z:{-.67f,.40f}) {
            b.loft(carbon,{side*.47f,z,.49f,.21f,-.36f},
                          {side*.47f,z-.10f,.47f,.16f,.35f});
            b.tank(carbon,side*.47f,z-.09f,.29f,.19f,.32f,.51f);
        }
    }
    // A pair of low turbine fairings straddles the mast. The bent runners
    // are octagonal tubes with two splayed mounting legs on either side.
    for(float side:{-1.f,1.f}) {
        featherVolume(b,white,{birdSection(-1.78f,.75f,.13f,.13f,side*.38f),
            birdSection(-1.47f,.83f,.33f,.24f,side*.38f),birdSection(-.43f,.92f,.36f,.28f,side*.38f),
            birdSection(.32f,.88f,.20f,.15f,side*.38f)});
        featherVolume(b,carbon,{birdSection(-1.88f,.77f,.12f,.10f,side*.38f),
            birdSection(-1.58f,.81f,.145f,.13f,side*.38f)});
        featherVolume(b,carbon,{birdSection(-1.91f,-1.17f,.055f,.065f,side*1.09f),
            birdSection(-1.70f,-1.23f,.078f,.078f,side*1.09f),birdSection(1.18f,-1.23f,.078f,.078f,side*1.09f),
            birdSection(1.63f,-1.08f,.061f,.073f,side*1.09f),birdSection(1.77f,-.96f,.047f,.057f,side*1.09f)});
        for(float z:{-.99f,.81f}) b.loft(carbon,{side*1.09f,z,.11f,.15f,-1.22f},
                                                    {side*.67f,z+.07f,.16f,.20f,-.48f});
    }
    b.tank(alloy,0,-.28f,.25f,.25f,1.02f,kShanghaiMainHub[1]);
    // Open fenestron with a substantial white shroud and a tapered fin.
    const float fy=kShanghaiTailHub[1], fz=kShanghaiTailHub[2];
    constexpr int segments=24;
    auto ring=[&](int j,float x,float r)->Point {
        const float a=6.28318531f*float(j%segments)/segments;
        return {x,fy+r*std::cos(a),fz+r*std::sin(a)};
    };
    for(int j=0;j<segments;++j) {
        b.quad(white,ring(j,.17f,.78f),ring(j+1,.17f,.78f),ring(j+1,.17f,.49f),ring(j,.17f,.49f));
        b.quad(white,ring(j,-.17f,.49f),ring(j+1,-.17f,.49f),ring(j+1,-.17f,.78f),ring(j,-.17f,.78f));
        b.quad(white,ring(j,-.17f,.78f),ring(j+1,-.17f,.78f),ring(j+1,.17f,.78f),ring(j,.17f,.78f));
        b.quad(navy,ring(j,.17f,.49f),ring(j+1,.17f,.49f),ring(j+1,-.17f,.49f),ring(j,-.17f,.49f));
    }
    b.loft(white,{0,fz-.05f,.31f,1.01f,fy+.56f},{0,fz-.39f,.16f,.56f,fy+1.62f});
    b.loft(white,{0,-3.66f,2.50f,.34f,.47f},{0,-3.68f,2.64f,.29f,.55f});
    // Permanent local police markings (警察) on both cabin doors. Place
    // the lettering directly on the sloping blue belt of this shell station.
    constexpr uint32_t policeMark[2][28]={
        {0x430100,0x430300,0xffff300,0x4307ff,0x1800e1c,0x1ffce18,0x300db18,0x600db30,
         0xdfcc1b0,0x10c80e0,0x10c81f0,0x1fd87bc,0x10fee0e,0x6000,0x7fffffe,0xfffffff,
         0,0xffffe0,0,0,0xffffe0,0,0xffffe0,0xffffe0,0xc00020,0xc00060,0xffffe0,0xc00060},
        {0x6000,0x6000,0x7000,0x7fffffe,0x7fffffe,0x6100006,0x6300006,0x701800,
         0x7fdffc,0xc0cc18,0x1818c38,0x3b38670,0x73f0360,0x60e03c0,0xcc01c0,0x7bfee0,
         0x73fe70,0x1e0003c,0x780000f,0xe3fffe6,0x7ffff0,0x3000,0x3100,0x3831c0,
         0xf030f0,0x3c0703c,0x707e00e,0x7c000}
    };
    for(float side:{-1.f,1.f}) {
        auto decal=[&](int col,int row)->Point {
            float z=-.46f+side*float(col-29)*.012f;
            float y=.005f-float(row)*.012f;
            float t=(z-stations[5].z)/(stations[6].z-stations[5].z);
            float width=std::lerp(stations[5].width,stations[6].width,t);
            float level=(y-std::lerp(stations[5].centerY,stations[6].centerY,t))/
                        std::lerp(stations[5].height,stations[6].height,t);
            return {side*(width*(1.f+level*(.05f/.42f))+.005f),y,z};
        };
        for(int ch=0;ch<2;++ch) for(int r=0;r<28;++r) {
            const auto bits=policeMark[ch][r];
            for(int x=0;x<28;) {
                if(!(bits & (1u<<(27-x)))) {++x;continue;}
                int start=x++;
                while(x<28 && (bits & (1u<<(27-x)))) ++x;
                int left=ch*31+start, right=ch*31+x;
                b.quad(white,decal(left,r+1),decal(left,r),decal(right,r),decal(right,r+1));
            }
        }
    }
    // Belly lettering on the ivory underside follows the Shanghai aircraft.
    constexpr unsigned badge[6][7]={{30,17,17,30,16,16,16},{14,17,17,17,17,17,14},
        {16,16,16,16,16,16,31},{31,4,4,4,4,4,31},{14,17,16,16,16,17,14},{31,16,16,30,16,16,31}};
    for(int ch=0;ch<6;++ch) for(int row=0;row<7;++row) {
        for(int col=0;col<5;++col) if(badge[ch][row] & (16u>>col)) {
            const float z=-.86f+float(6*ch+col)*.05f;
            const float x=.175f-float(row)*.05f;
            b.box(navy,x,z,.051f,.051f,-.949f,-.942f);
        }
    }
    // Each rotor mesh uses its own shaft as the origin; the renderer
    // composes the local spin after the airframe transform.
    b.part=kShanghaiPoliceRotor;
    b.tank(alloy,0,0,.38f,.38f,-.075f,.075f);
    auto blade=[&](float a,float root,float radius,float chord,bool tail) {
        const float sn=std::sin(a),cs=std::cos(a);
        auto vertex=[&](float r,float c,float thick)->Point {
            const float x=r*cs-c*sn,z=r*sn+c*cs;
            return tail ? Point{thick,x,z} : Point{x,thick,z};
        };
        const float thickness=tail?.015f:.044f;
        auto span=[&](float r0,float r1,float offset0,float offset1,uint32_t mat) {
            std::array<Point,4> top{vertex(r0,offset0,thickness),vertex(r0,offset0+chord,thickness),
                                    vertex(r1,offset1+chord,thickness),vertex(r1,offset1,thickness)};
            auto bottom=top;
            for(auto& p:bottom)p[tail?0:1]-=2.f*thickness;
            if(tail){std::reverse(top.begin(),top.end());std::reverse(bottom.begin(),bottom.end());}
            b.quad(mat,top[0],top[1],top[2],top[3]);
            b.quad(mat,bottom[3],bottom[2],bottom[1],bottom[0]);
            for(int j=0;j<4;++j) b.quad(mat,top[j],bottom[j],bottom[(j+1)%4],top[(j+1)%4]);
        };
        span(root,radius*.90f,0.f,-chord*.42f,carbon);
        span(radius*.90f,radius,-chord*.42f,-chord*.60f,tail ? carbon : alloy);
    };
    for(int j=0;j<4;++j) blade(float(j)*1.57079633f,.13f,4.86f,.19f,false);
    b.part=kShanghaiPoliceFan;
    b.box(alloy,0,0,.21f,.16f,-.08f,.08f);
    for(int j=0;j<10;++j) blade(float(j)*.62831853f,.07f,.48f,.051f,true);
    return b.finish();
}

Bmesh buildCityBird(CityBirdSpecies species) {
    const bool egret=species==CityBirdSpecies::Egret;
    const bool heron=species==CityBirdSpecies::NightHeron;
    const uint32_t body=heron ? kNightHeronBody : egret ? kEgretBody : kKiteBody;
    const uint32_t mat=egret ? 33u : 26u;
    ModuleBuilder b{body,{}};
    if (heron) {
        // Stocky pale underside and folded neck, with a black mantle and crown.
        // Stretch the body length without moving the wing hinges.
        auto heronSection=[](float z,float y,float width,float depth,float x=0.f) {
            return birdSection(z*1.2f,y,width,depth,x);
        };
        featherVolume(b,33,{
            heronSection(-.28f,-.015f,.025f,.027f),heronSection(-.20f,-.012f,.085f,.075f),
            heronSection(-.045f,-.004f,.125f,.105f),heronSection(.085f,.012f,.105f,.100f),
            heronSection(.145f,.045f,.066f,.070f),heronSection(.198f,.090f,.055f,.052f),
            heronSection(.255f,.092f,.044f,.040f),heronSection(.277f,.084f,.025f,.024f)});
        featherVolume(b,37,{
            heronSection(-.30f,.036f,.031f,.014f),heronSection(-.20f,.062f,.077f,.023f),
            heronSection(-.045f,.090f,.105f,.029f),heronSection(.075f,.096f,.088f,.028f),
            heronSection(.14f,.092f,.046f,.023f)});
        featherVolume(b,26,{
            heronSection(-.36f,-.012f,.045f,.009f),heronSection(-.27f,-.008f,.078f,.018f),
            heronSection(-.16f,0.f,.055f,.025f)});
        featherVolume(b,37,{
            heronSection(.175f,.126f,.037f,.013f),heronSection(.218f,.137f,.047f,.018f),
            heronSection(.264f,.122f,.030f,.012f)});
        featherVolume(b,37,{
            heronSection(.257f,.085f,.026f,.021f),heronSection(.315f,.082f,.017f,.014f),
            heronSection(.375f,.077f,.0025f,.0025f)});
        // The tucked feet leave only short toes visible beyond the tail.
        for (float side:{-1.f,1.f})
            featherVolume(b,37,{
                heronSection(-.395f,-.030f,.003f,.003f,side*.040f),
                heronSection(-.365f,-.029f,.006f,.005f,side*.040f),
                heronSection(-.27f,-.026f,.009f,.007f,side*.038f)});
    } else {
        featherVolume(b,mat,{
            birdSection(-.30f,-.012f,.018f,.025f),birdSection(-.20f,-.008f,.071f,.067f),
            birdSection(-.054f,-.006f,.105f,.091f),birdSection(.072f,.002f,.084f,.085f),
            birdSection(.128f,.018f,.046f,.050f)});
        if (egret) {
            // Great egrets tuck the neck into an S in flight, with the legs visibly
            // extending aft of their short white tail and a long, straight bill.
            featherVolume(b,mat,{
                birdSection(.054f,.027f,.054f,.055f),birdSection(.128f,.043f,.058f,.068f),
                birdSection(.175f,.084f,.044f,.067f),birdSection(.208f,.125f,.044f,.049f),
                birdSection(.257f,.124f,.043f,.040f),birdSection(.284f,.117f,.025f,.023f)});
            featherVolume(b,26,{
                birdSection(.261f,.118f,.025f,.022f),birdSection(.328f,.115f,.018f,.014f),
                birdSection(.452f,.103f,.0025f,.0025f)});
            featherVolume(b,mat,{
                birdSection(-.389f,-.020f,.069f,.011f),birdSection(-.293f,-.009f,.087f,.022f),
                birdSection(-.182f,-.003f,.055f,.025f)});
            for (float side:{-1.f,1.f})
                featherVolume(b,37,{
                    birdSection(-.645f,-.090f,.004f,.004f,side*.050f),
                    birdSection(-.575f,-.084f,.009f,.006f,side*.047f),
                    birdSection(-.380f,-.066f,.009f,.009f,side*.043f),
                    birdSection(-.166f,-.050f,.013f,.012f,side*.038f)});
        } else {
            featherVolume(b,mat,{
                birdSection(.078f,.033f,.069f,.065f),birdSection(.155f,.061f,.059f,.063f),
                birdSection(.206f,.062f,.045f,.048f),birdSection(.225f,.052f,.025f,.028f)});
            featherVolume(b,37,{
                birdSection(.202f,.055f,.031f,.023f),birdSection(.244f,.048f,.019f,.016f),
                birdSection(.264f,.019f,.005f,.007f)});
            // Long outer rectrices frame the shallow V of the black kite's tail.
            for (float side:{-1.f,1.f})
                featherVolume(b,mat,{
                    birdSection(-.452f,-.025f,.016f,.0045f,side*.112f),
                    birdSection(-.396f,-.020f,.040f,.008f,side*.082f),
                    birdSection(-.330f,-.018f,.071f,.010f,side*.047f),
                    birdSection(-.173f,-.010f,.038f,.018f,side*.019f)});
        }
    }
    birdWing(b,body,species,true);
    birdWing(b,body,species,false);
    return b.finish();
}

namespace {
#include "blimp_signs.inc"

bool signPixel(const BlimpSignFace& face, uint32_t x, uint32_t y) noexcept {
    const char digit = face.rows[y*((face.width+3)/4)+x/4];
    const unsigned bits = digit <= '9' ? digit-'0' : digit-'a'+10;
    return (bits & (8u >> (x%4))) != 0u;
}
}

const BlimpSigns& cityBlimpSigns(std::string_view languageTag) noexcept {
    for (const auto& signs : kBlimpSigns) {
        if (signs.languageTag == languageTag) return signs;
    }
    return kBlimpSigns[0]; // The source catalog, en-US.
}

Bmesh buildCityBlimp(const BlimpSigns& signs) {
    ModuleBuilder b{kSkyBlimp,{}};
    constexpr float halfLength=9.f, height=2.75f, beam=2.55f;
    constexpr float pi=3.14159265f;
    auto radius=[](float x) {return std::sqrt(std::max(0.f,1.f-x*x/(9.f*9.f)));};
    auto skin=[&](float x,float angle,float raised) -> Point {
        const float r=radius(x);
        return {x,(r*height+raised)*std::cos(angle),(r*beam+raised)*std::sin(angle)};
    };
    // A broadside airship. Narrow raised strips trace the sewn longitudinal
    // gores, converging at both nose caps just as they would on the real fabric.
    constexpr int rings=24, sectors=32;
    auto sectionX=[&](int i) {return halfLength*std::sin(-1.563f+3.126f*float(i)/rings);};
    for(int i=0;i<rings;++i) {
        const float x0=sectionX(i), x1=sectionX(i+1);
        for(int j=0;j<sectors;++j) {
            const float a=j*(2*pi/sectors), c=(j+1)*(2*pi/sectors);
            b.quad(33,skin(x0,a,0),skin(x0,c,0),skin(x1,c,0),skin(x1,a,0));
            if(j%4==0 && i && i<rings-1) {
                b.quad(26,skin(x0,a-.011f,.013f),skin(x0,a+.011f,.013f),
                          skin(x1,a+.011f,.013f),skin(x1,a-.011f,.013f));
            }
        }
    }
    for(int i:{0,rings}) {
        const float x=sectionX(i);
        const float step=(i ? 1.f : -1.f)*(2*pi/sectors);
        for(int j=1;j<sectors-2;j+=2)
            b.quad(26,skin(x,0,0),skin(x,j*step,0),skin(x,(j+1)*step,0),skin(x,(j+2)*step,0));
    }
    // Fins with physical thickness. The lighter edge stays visible in silhouette.
    for(int vane=0;vane<4;++vane) {
        // The X-tail leaves the passenger-facing equator clear for the sign.
        const float a=(float(vane)+.5f)*pi*.5f;
        auto finPoint=[&](float x,float radial,float offset) -> Point {
            return {x,radial*std::cos(a)-offset*std::sin(a),radial*std::sin(a)+offset*std::cos(a)};
        };
        const std::array<Vec2,4> shape{{{-6.22f,1.12f},{-7.75f,3.25f},{-9.09f,3.36f},{-8.19f,.69f}}};
        std::array<Point,4> nearFace{},farFace{};
        for(int j=0;j<4;++j) {
            nearFace[j]=finPoint(shape[j][0],shape[j][1],.075f);
            farFace[j]=finPoint(shape[j][0],shape[j][1],-.075f);
        }
        b.quad(24,nearFace[0],nearFace[1],nearFace[2],nearFace[3]);
        b.quad(24,farFace[3],farFace[2],farFace[1],farFace[0]);
        for(int j=0;j<4;++j) {
            const int k=(j+1)%4;
            b.quad(26,nearFace[j],farFace[j],farFace[k],nearFace[k]);
        }
    }
    // Frames, glazed cabin and the rounded belly of the suspended gondola.
    for(float x:{-1.28f,1.51f}) b.box(26,x,0,.13f,1.03f,-3.16f,-2.53f);
    b.loft(24,{.14f,0,3.68f,.84f,-3.89f},{.14f,0,4.34f,1.14f,-3.52f});
    b.loft(11,{.14f,0,4.34f,1.14f,-3.52f},{.32f,0,3.37f,.98f,-3.12f});
    for(float x:{-.89f,-.16f,.57f,1.30f})
        b.box(26,x,0,.080f,1.16f,-3.52f,-3.14f);

    // Each face carries a complete shaped phrase. Its positive X points to
    // a viewer's right even on the reverse, including for Arabic lettering.
    constexpr float panelHalfWidth=7.18f, panelMargin=.60f;
    for(float side:{-1.f,1.f}) {
        auto panelPoint=[&](float x,float y,float offset)->Point {
            const float localX=.24f-side*x;
            return {localX,y,side*(beam*std::sqrt(std::max(0.f,1.f-localX*localX/(halfLength*halfLength)-y*y/(height*height)))+offset)};
        };
        auto ink=[&](uint32_t material,float left,float right,float low,float high,float offset) {
            b.quad(material,panelPoint(left,low,offset),panelPoint(left,high,offset),
                            panelPoint(right,high,offset),panelPoint(right,low,offset));
        };
        // Strips follow the convex hull; a single flat slab would cut through it.
        for(int col=0;col<28;++col) {
            constexpr float stripWidth=2.f*panelHalfWidth/28.f;
            const float left=-panelHalfWidth+stripWidth*col,right=left+stripWidth;
            for(int row=0;row<6;++row) {
                const float y=-1.32f+.44f*row;
                ink(11,left,right,y,y+.44f,.075f);
            }
            ink(26,left,right,1.26f,1.32f,.094f);
            ink(26,left,right,-1.32f,-1.26f,.094f);
        }
        const auto& face = side < 0 ? signs.front : signs.back;
        const float pitch = std::min(2.f*(panelHalfWidth-panelMargin)/face.width,2.18f/face.height);
        const float left = -0.5f*face.width*pitch, top = 0.5f*face.height*pitch;
        // Split long connected headline strokes so their chords stay clear of
        // the curved panel. Short horizontal ink runs need just one quad.
        const uint32_t maxRun = std::max(1u,static_cast<uint32_t>(0.48f/pitch));
        for (uint32_t row=0; row<face.height; ++row) {
            const float high = top-row*pitch;
            for (uint32_t col=0; col<face.width;) {
                if (!signPixel(face,col,row)) { ++col; continue; }
                const uint32_t first = col++;
                while (col<face.width && col-first<maxRun && signPixel(face,col,row)) ++col;
                ink(15,left+first*pitch,left+col*pitch,high-pitch,high,.120f);
            }
        }
    }
    return b.finish();
}

uint32_t selectCityModuleLod(float distanceWorld,float worldUnitsPerMeter,uint32_t seed) noexcept {
    // Adjacent buildings change finer details at different positions. All tiers
    // retain their major profile, and no LOD choice depends on playback history.
    const float phase=.94f+.12f*float(seed&255u)/255.f;
    if(distanceWorld < 120.f*worldUnitsPerMeter*phase) return 0;
    if(distanceWorld < 350.f*worldUnitsPerMeter*phase) return 1;
    return 2;
}

float cityDetailScale(float distanceWorld,float worldUnitsPerMeter,uint32_t seed,uint32_t detailTier) noexcept {
    if(detailTier==0) return 1.f;
    const float phase=.94f+.12f*float(seed&255u)/255.f;
    const float end=(detailTier==1 ? 120.f : 350.f)*worldUnitsPerMeter*phase;
    const float t=std::clamp((end-distanceWorld)/(.18f*end),0.f,1.f);
    return t*t*(3.f-2.f*t);
}

void appendCityModules(CityModuleLayout& layout,uint32_t kit,Bmesh& authored) {
    if(authored.proceduralFallback || (kit!=1 && kit!=2)) return;
    const bool taipei=kit==2;
    // The deposited legacy and preview payloads carry different city layouts.
    // Any new surveyed kit stays fully authored until its exporter opts in.
    const bool legacy=taipei ? authored.sourcePayloadCrc==0x0019c664u && authored.vertices.size()==471384u
                             : authored.sourcePayloadCrc==0x751738d4u && authored.vertices.size()==128418u;
    const bool basinKit=taipei ? authored.sourcePayloadCrc==0x252bd557u : authored.sourcePayloadCrc==0x300082cdu;
    if(!legacy && !basinKit) return;
    const float scale=taipei ? .08f : 1.f;
    const float originX=taipei ? 18.5f : 0.f,originZ=taipei ? 60.f : 0.f;
    std::vector<Site> sites;
    // One rooftop feature per parcel. Pick the tallest flat roof at split-level sites.
    std::map<std::array<int32_t,2>,Site> crowns;
    std::vector<uint8_t> replaced(authored.indices.size()/3);
    for(const auto& sub:authored.submeshes) {
        if((sub.part!=3 && sub.part!=4) || (sub.material!=5 && sub.material!=13 && sub.material!=14)) continue;
        for(const auto& shell:connectedShells(authored,sub)) {
            float bottom=1.e20f,top=-1.e20f;
            for(const auto& p:shell.points) {bottom=std::min(bottom,p[1]);top=std::max(top,p[1]);}
            const float height=top-bottom;
            if(height*scale<3.f) continue;
            // Only the procedural basin blocks have these three original topology
            // signatures and the -0.9 ground plane. Custom hero buildings stay intact.
            const size_t triangles=shell.faces.size();
            const bool basin=std::abs(bottom*scale+.9f)<.005f && (triangles==12 || triangles==28 || triangles==44);
            std::vector<Vec2> face;
            for(const auto& p:shell.points) {
                if(std::abs(p[1]-(basin?bottom:top))*scale<.002f) face.push_back({p[0],p[2]});
            }
            const Footprint plot=fitFootprint(std::move(face));
            if(std::min(plot.width,plot.depth)*scale<1.5f) continue;
            const float wx=originX+plot.x*scale,wz=originZ+plot.z*scale;
            const uint32_t seed=mixBits(kit*7919u ^ mixBits(static_cast<uint32_t>(std::lround(wx*16.f))) ^
                                         mixBits(static_cast<uint32_t>(std::lround(wz*16.f))+127u));
            Site site{plot,bottom,height,sub.part,sub.material,seed%3,seed};
            if(basin) {
                sites.push_back(site);
                for(uint32_t f:shell.faces) replaced[sub.firstIndex/3+f]=1;
            } else if(wz>=18.f && wz<=160.f && std::abs(wx)<115.f && height*scale>8.f
                      && std::min(plot.width,plot.depth)*scale>=1.65f
                      && std::max(plot.width,plot.depth)*scale<16.f
                      && std::abs(wx-originX)+std::abs(wz-originZ)>6.f) {
                site.bottom=top-.025f/scale;
                site.height=std::clamp(.23f*height,1.7f/scale,5.5f/scale);
                constexpr uint32_t profiles[]{3,7,8};
                site.style=profiles[seed%3u];
                const std::array<int32_t,2> cell{int32_t(std::floor(wx/7.f)),int32_t(std::floor(wz/7.f))};
                auto [it,inserted]=crowns.try_emplace(cell,site);
                if(!inserted && site.bottom>it->second.bottom) it->second=site;
            }
        }
    }
    if(legacy) addLegacyDistricts(sites,kit);
    if(taipei) addXinyiStreetFronts(sites);
    else if(basinKit) {
        // This platform is present only in the expanded Shenzhen mesh. Its five
        // original supports are 3.72 scene units apart, north of the moving train.
        sites.push_back({{-9.56f,41.90f,18.60f,1.70f,1,0},6.12f,1.28f,2,11,9,mixBits(697u)});
    }
    if(sites.empty()) return;
    for(const auto& [cell,crown]:crowns) sites.push_back(crown);
    // Rooftop crowns and clutter on the generated towers, then (Taipei) street trees, lamps and planters.
    std::vector<Site> roofCrowns;
    std::vector<FreePlacement> extras;
    addRooftops(sites,kit,roofCrowns,extras);
    sites.insert(sites.end(),roofCrowns.begin(),roofCrowns.end());
    if(taipei) plantStreets(authored,sites,extras);

    std::map<std::array<uint32_t,2>,std::array<uint32_t,3>> prototypes;
    for(const Site& site:sites) {
        const auto& p=site.plot;
        auto [it,inserted]=prototypes.try_emplace({site.style,site.material});
        if(inserted) for(uint32_t lod=0;lod<3;++lod) {
            it->second[lod]=static_cast<uint32_t>(layout.modules.size());
            layout.modules.push_back(makeModule(kit,site.style,site.material,lod));
        }
        CityModulePlacement placement;
        placement.kit=kit;placement.part=site.part;placement.seed=site.seed;placement.modules=it->second;
        placement.rows={p.width*p.cosine,0,-p.depth*p.sine,p.x, 0,site.height,0,site.bottom,
                        p.width*p.sine,0,p.depth*p.cosine,p.z};
        // The maxima cover every tier including the tallest fin and the street canopy.
        placement.center={p.x,site.bottom+.59f*site.height,p.z};
        placement.radius=std::sqrt(.31f*p.width*p.width+.33f*p.depth*p.depth+.35f*site.height*site.height);
        placement.chunk={int32_t(std::floor((originX+p.x*scale)/44.f)),int32_t(std::floor((originZ+p.z*scale)/44.f))};
        layout.placements.push_back(placement);
    }
    for(const FreePlacement& e:extras) {
        auto [it,inserted]=prototypes.try_emplace({e.style,0u});
        if(inserted) for(uint32_t lod=0;lod<3;++lod) {
            it->second[lod]=static_cast<uint32_t>(layout.modules.size());
            layout.modules.push_back(isRooftopStyle(e.style) ? makeRooftop(e.style,lod)
                                     : isGroveStyle(e.style) ? makeGrove(e.style,lod) : makeStreetFurniture(e.style,lod));
        }
        CityModulePlacement placement;
        placement.kit=kit;placement.part=e.part;placement.seed=e.seed;placement.modules=it->second;
        const float c=std::cos(e.yaw)*e.scale,s=std::sin(e.yaw)*e.scale;
        placement.rows={c,0,-s,e.x, 0,e.scale,0,e.y, s,0,c,e.z};
        // The exact bounding sphere of every detail level's box.
        std::array<float,6> box{1.e20f,1.e20f,1.e20f,-1.e20f,-1.e20f,-1.e20f};
        for(uint32_t id:placement.modules) for(int a=0;a<3;++a) {
            box[a]=std::min(box[a],layout.modules[id].bounds[a]);
            box[a+3]=std::max(box[a+3],layout.modules[id].bounds[a+3]);
        }
        auto toKit=[&](float ux,float uy,float uz) {
            return Point{placement.rows[0]*ux+placement.rows[1]*uy+placement.rows[2]*uz+placement.rows[3],
                         placement.rows[4]*ux+placement.rows[5]*uy+placement.rows[6]*uz+placement.rows[7],
                         placement.rows[8]*ux+placement.rows[9]*uy+placement.rows[10]*uz+placement.rows[11]};
        };
        placement.center=toKit(.5f*(box[0]+box[3]),.5f*(box[1]+box[4]),.5f*(box[2]+box[5]));
        float radius2=0.f;
        for(int corner=0;corner<8;++corner) {
            const Point q=toKit(box[corner&1 ? 3 : 0],box[corner&2 ? 4 : 1],box[corner&4 ? 5 : 2]);
            radius2=std::max(radius2,(q[0]-placement.center[0])*(q[0]-placement.center[0])+
                                     (q[1]-placement.center[1])*(q[1]-placement.center[1])+
                                     (q[2]-placement.center[2])*(q[2]-placement.center[2]));
        }
        // Small objects far from the kit origin: pad for the rounding of their translated corners.
        placement.radius=std::sqrt(radius2)*1.0001f+2.e-6f*(std::abs(placement.center[0])+
            std::abs(placement.center[1])+std::abs(placement.center[2])+1.f);
        placement.chunk={int32_t(std::floor((originX+e.x*scale)/44.f)),int32_t(std::floor((originZ+e.z*scale)/44.f))};
        layout.placements.push_back(placement);
        if(e.style==kStreetLamp) {
            layout.streetLamps.push_back(CityStreetLampSource{kit, e.seed, placement.rows});
        }
    }
    // Legacy districts extend the scene around an intact authored footprint.
    if(legacy) return;
    // Compact the source geometry as well. Converted city blocks need neither
    // their old indices nor their split 64-byte UV/normal vertices on the GPU.
    std::vector<uint32_t> indices;
    std::vector<BmeshVertex> vertices;
    std::vector<BmeshSubmesh> submeshes;
    indices.reserve(authored.indices.size());
    vertices.reserve(authored.vertices.size());
    for(auto sub:authored.submeshes) {
        const uint32_t begin=sub.firstIndex,end=begin+sub.indexCount;
        const uint32_t oldBase=sub.firstVertex;
        std::vector<uint32_t> remap(sub.vertexCount,UINT32_MAX);
        sub.firstIndex=static_cast<uint32_t>(indices.size());
        sub.firstVertex=static_cast<uint32_t>(vertices.size());
        for(uint32_t i=begin;i<end;i+=3) {
            if(replaced[i/3]) continue;
            for(uint32_t j=0;j<3;++j) {
                const auto original=authored.indices[i+j];
                auto& compacted=remap[original-oldBase];
                if(compacted==UINT32_MAX) {
                    compacted=static_cast<uint32_t>(vertices.size());
                    vertices.push_back(authored.vertices[original]);
                }
                indices.push_back(compacted);
            }
        }
        sub.indexCount=static_cast<uint32_t>(indices.size())-sub.firstIndex;
        sub.vertexCount=static_cast<uint32_t>(vertices.size())-sub.firstVertex;
        if(sub.indexCount) submeshes.push_back(sub);
    }
    authored.indices=std::move(indices);
    authored.vertices=std::move(vertices);
    authored.submeshes=std::move(submeshes);
}

CityPracticalLightTable buildCityPracticalLights(
    const CityModuleLayout& layout,
    const Bmesh* shanghai,
    const Bmesh* shenzhen,
    const Bmesh* taipei)
{
    struct Candidate {
        uint32_t set = 0; // 0 = Taipei (0.080 u/m), 1 = Shanghai (1.0 u/m), 2 = Shenzhen (world space)
        CityPracticalLight light{};
        float score = 0.0f;           // intensity * rangeMeters^2 (metric-normalized for fair cross-set cap)
        uint16_t stableId = 0;        // 16-bit fixture id stored in flags[8..23]
        std::array<int32_t, 3> qPos{}; // quantized set-space centre for deterministic collision tie-break
        uint32_t buildIndex = 0;      // monotonic construction index (final tie-break)
    };

    std::vector<Candidate> candidates;
    candidates.reserve(256);
    uint32_t nextBuildIndex = 0u;

    auto addCandidate = [&](uint32_t set,
                            const Point& a,
                            const Point& b,
                            float radius,
                            float range,
                            const Point& color,
                            bool isTube,
                            bool unitScaleOneToOne,
                            uint32_t stableHash) {
        if (!std::isfinite(range) || range <= 1e-4f) return;
        const float luma = 0.2126f * color[0] + 0.7152f * color[1] + 0.0722f * color[2];
        if (!std::isfinite(luma) || luma <= 1e-6f) return;

        const float dx = b[0] - a[0], dy = b[1] - a[1], dz = b[2] - a[2];
        const bool tube = isTube && (dx * dx + dy * dy + dz * dz > 1e-8f);
        const uint16_t sid = static_cast<uint16_t>(mixBits(stableHash) & 0xFFFFu);
        const float unitsPerMeter = unitScaleOneToOne ? 1.0f : 0.080f;
        const float rangeMeters = range / unitsPerMeter;
        // Scale color intensity to physical metric wattage so Taipei (0.080 u/m) and Shanghai (1.0 u/m)
        // compare fairly under the global 128-light budget.
        const float metricIntensity = luma / (unitsPerMeter * unitsPerMeter);

        Candidate c{};
        c.set = set;
        c.light.posA[0] = a[0]; c.light.posA[1] = a[1]; c.light.posA[2] = a[2];
        c.light.radius = radius;
        c.light.posB[0] = tube ? b[0] : a[0];
        c.light.posB[1] = tube ? b[1] : a[1];
        c.light.posB[2] = tube ? b[2] : a[2];
        c.light.range = range;
        c.light.color[0] = color[0]; c.light.color[1] = color[1]; c.light.color[2] = color[2];
        c.light.flags = (tube ? 1u : 0u) | (unitScaleOneToOne ? 4u : 0u) | (static_cast<uint32_t>(sid) << 8u);
        c.score = metricIntensity * rangeMeters * rangeMeters;
        c.stableId = sid;
        const float mx = 0.5f * (c.light.posA[0] + c.light.posB[0]);
        const float my = 0.5f * (c.light.posA[1] + c.light.posB[1]);
        const float mz = 0.5f * (c.light.posA[2] + c.light.posB[2]);
        c.qPos = {
            static_cast<int32_t>(std::lround(mx * 100.0f)),
            static_cast<int32_t>(std::lround(my * 100.0f)),
            static_cast<int32_t>(std::lround(mz * 100.0f))
        };
        c.buildIndex = nextBuildIndex++;
        candidates.push_back(c);
    };

    // Helper: extract connected fixture shells from a specific (part, material) submesh and emit
    // tube lights along each shell's longest horizontal axis (or point lights for compact fixtures).
    auto extractAuthoredShells = [&](const Bmesh* mesh,
                                     uint32_t set,
                                     uint32_t wantPart,
                                     uint32_t wantMat,
                                     float coordScale,
                                     bool unitScaleOneToOne,
                                     float radius,
                                     float range,
                                     const Point& color,
                                     auto&& acceptShell) {
        if (!mesh || mesh->proceduralFallback) return;
        for (size_t si = 0; si < mesh->submeshes.size(); ++si) {
            const auto& sub = mesh->submeshes[si];
            if (sub.part != wantPart || sub.material != wantMat) continue;
            auto shells = connectedShells(*mesh, sub);
            struct ShellBox {
                Point lo, hi, ctr;
                float sx, sy, sz;
            };
            std::vector<ShellBox> boxes;
            boxes.reserve(shells.size());
            for (const auto& sh : shells) {
                if (sh.points.empty()) continue;
                Point lo{1e20f, 1e20f, 1e20f}, hi{-1e20f, -1e20f, -1e20f};
                for (const auto& p : sh.points) {
                    for (int a = 0; a < 3; ++a) {
                        lo[a] = std::min(lo[a], p[a]);
                        hi[a] = std::max(hi[a], p[a]);
                    }
                }
                const Point ctr{0.5f * (lo[0] + hi[0]), 0.5f * (lo[1] + hi[1]), 0.5f * (lo[2] + hi[2])};
                const float sx = hi[0] - lo[0], sy = hi[1] - lo[1], sz = hi[2] - lo[2];
                if (!acceptShell(ctr, sx, sy, sz)) continue;
                boxes.push_back(ShellBox{lo, hi, ctr, sx, sy, sz});
            }
            // Sort deterministically by quantized shell centre before emitting.
            std::sort(boxes.begin(), boxes.end(), [](const ShellBox& a, const ShellBox& b) {
                const auto key = [](const ShellBox& x) {
                    return std::tuple<int32_t, int32_t, int32_t>{
                        static_cast<int32_t>(std::lround(x.ctr[0] * 100.0f)),
                        static_cast<int32_t>(std::lround(x.ctr[1] * 100.0f)),
                        static_cast<int32_t>(std::lround(x.ctr[2] * 100.0f))};
                };
                return key(a) < key(b);
            });
            for (const auto& box : boxes) {
                const float cx = box.ctr[0] * coordScale;
                const float cy = box.ctr[1] * coordScale;
                const float cz = box.ctr[2] * coordScale;
                const float halfX = 0.5f * box.sx * coordScale;
                const float halfZ = 0.5f * box.sz * coordScale;
                const float minTubeHalf = unitScaleOneToOne ? 0.08f : 0.008f;
                Point pA{cx, cy, cz}, pB{cx, cy, cz};
                bool isTube = false;
                if (halfX >= halfZ && halfX > minTubeHalf) {
                    pA[0] = cx - halfX; pB[0] = cx + halfX; isTube = true;
                } else if (halfZ > halfX && halfZ > minTubeHalf) {
                    pA[2] = cz - halfZ; pB[2] = cz + halfZ; isTube = true;
                }
                const uint32_t h = mixBits(set * 0x9E3779B9u ^ wantPart * 2654435761u ^ wantMat * 40503u)
                                 ^ mixBits(static_cast<uint32_t>(std::lround(box.ctr[0] * 16.0f)) * 73856093u
                                         ^ static_cast<uint32_t>(std::lround(box.ctr[2] * 16.0f)) * 19349663u
                                         ^ static_cast<uint32_t>(std::lround(box.ctr[1] * 16.0f)) * 83492791u);
                addCandidate(set, pA, pB, radius, range, color, isTube, unitScaleOneToOne, h);
            }
        }
    };

    // -------------------------------------------------------------------------
    // Set 0: Taipei district (0.080 units/m canonical district space)
    // Sources: procedural kStreetLamp luminaires (city_modules.cpp:784/1745) and
    // authored Xinyi avenue luminaires (taipei_101_hero part=5 mat=16).
    // -------------------------------------------------------------------------
    {
        constexpr float kTaipeiScale = 0.080f;
        constexpr float kTaipeiTubeRadius = 0.18f * kTaipeiScale; // 0.0144 units
        // Procedural kStreetLamp placements: luminaire box at local x in [0.095, 0.225], y = 0.9275, z = 0.
        for (size_t i = 0; i < layout.streetLamps.size(); ++i) {
            const auto& lamp = layout.streetLamps[i];
            if (lamp.kit != 2u) continue;
            auto toDistrict = [&](float ux, float uy, float uz) -> Point {
                const float mx = lamp.rows[0] * ux + lamp.rows[1] * uy + lamp.rows[2] * uz + lamp.rows[3];
                const float my = lamp.rows[4] * ux + lamp.rows[5] * uy + lamp.rows[6] * uz + lamp.rows[7];
                const float mz = lamp.rows[8] * ux + lamp.rows[9] * uy + lamp.rows[10] * uz + lamp.rows[11];
                return {mx * kTaipeiScale, my * kTaipeiScale, mz * kTaipeiScale};
            };
            const Point a = toDistrict(0.095f, 0.9275f, 0.0f);
            const Point b = toDistrict(0.225f, 0.9275f, 0.0f);
            const float cx = 0.5f * (a[0] + b[0]), cz = 0.5f * (a[2] + b[2]);
            // Prioritize Xinyi arterial lamps surrounding Taipei 101 / Sanctuary sightlines.
            const float coreDist = std::hypot(cx + 12.0f, cz + 28.0f);
            const float tier = (coreDist < 28.0f) ? 1.25f : ((coreDist < 55.0f) ? 0.92f : 0.65f);
            const float range = (24.0f * (coreDist < 28.0f ? 1.15f : 0.95f)) * kTaipeiScale;
            const Point col{0.44f * tier, 0.26f * tier, 0.11f * tier};
            const uint32_t h = mixBits(lamp.seed ^ (static_cast<uint32_t>(i) * 0x45D9F3Bu) ^ 0x11000001u);
            addCandidate(0u, a, b, kTaipeiTubeRadius, range, col, true, false, h);
        }
        // Authored Taipei avenue streetlamps (part=5, mat=16, in Taipei metres -> scaled by 0.080).
        extractAuthoredShells(
            taipei, 0u, 5u, 16u, kTaipeiScale, false, kTaipeiTubeRadius, 28.0f * kTaipeiScale,
            Point{0.50f, 0.30f, 0.13f},
            [](const Point& ctr, float sx, float sy, float sz) {
                (void)sy;
                return std::max(sx, sz) < 12.0f && ctr[1] > 2.0f && ctr[1] < 20.0f;
            });
    }

    // -------------------------------------------------------------------------
    // Set 1: Shanghai bridge & Bund waterfront (1.0 units/m world space)
    // Fixtures sit at their exact authored bridge truss, sconce, bollard and quay elevations.
    // -------------------------------------------------------------------------
    {
        constexpr float kShanghaiRadius = 0.18f;
        // Bridge steel-truss lamps (part=1 mat=16, y=1.42m / 4.66m)
        extractAuthoredShells(
            shanghai, 1u, 1u, 16u, 1.0f, true, kShanghaiRadius, 16.0f,
            Point{2.1f, 1.20f, 0.48f},
            [](const Point&, float sx, float, float sz) { return std::max(sx, sz) < 4.0f; });
        // Bridge upper walkway sconces (part=1 mat=15, y=2.28m)
        extractAuthoredShells(
            shanghai, 1u, 1u, 15u, 1.0f, true, kShanghaiRadius, 15.0f,
            Point{1.85f, 1.22f, 0.62f},
            [](const Point&, float sx, float, float sz) { return std::max(sx, sz) < 4.0f; });
        // Open river span deck bollards (part=2 mat=16, y=0.88m)
        extractAuthoredShells(
            shanghai, 1u, 2u, 16u, 1.0f, true, kShanghaiRadius, 12.0f,
            Point{1.65f, 0.92f, 0.36f},
            [](const Point&, float sx, float, float sz) { return std::max(sx, sz) < 4.0f; });
        // Bund waterfront promenade lamps (part=0 mat=16, y=0.54m, z=66.8m; skip submerged buoys y<0)
        extractAuthoredShells(
            shanghai, 1u, 0u, 16u, 1.0f, true, kShanghaiRadius, 16.0f,
            Point{1.75f, 1.00f, 0.42f},
            [](const Point& ctr, float sx, float, float sz) {
                return ctr[1] > 0.0f && std::max(sx, sz) < 4.0f;
            });
    }

    // -------------------------------------------------------------------------
    // Set 2: Shenzhen district & harbor seawall/apron (world space)
    // Explicitly excludes the terminal lounge 18.4-unit strip (m2_mesh.hlsl:3571)
    // and immediate vertiport pad deck so no duplicate practical overlaps it.
    // -------------------------------------------------------------------------
    {
        constexpr float kShenzhenRadius = 0.18f;
        // Harbor seawall promenade lamps (part=0 mat=16, y=0.42..4.72)
        extractAuthoredShells(
            shenzhen, 2u, 0u, 16u, 1.0f, true, kShenzhenRadius, 15.0f,
            Point{3.4f, 1.95f, 0.85f},
            [](const Point&, float sx, float, float sz) { return std::max(sx, sz) < 4.0f; });
        // Outer apron perimeter lamps (part=1 mat=16, z=-17.50) — exclude terminal strip & pad core
        extractAuthoredShells(
            shenzhen, 2u, 1u, 16u, 1.0f, true, kShenzhenRadius, 15.0f,
            Point{3.6f, 2.10f, 0.92f},
            [](const Point& ctr, float sx, float, float sz) {
                if (std::max(sx, sz) >= 4.0f) return false; // skip long pad edge strips
                // Exclude terminal lounge strip & vertiport pad region around X=[-16,10], Z=[-14,4]
                if (ctr[0] >= -16.0f && ctr[0] <= 10.0f && ctr[2] >= -14.0f && ctr[2] <= 4.0f) return false;
                return true;
            });
    }

    // Enforce global <= 128 light budget: keep descending score (intensity * range^2),
    // tie-breaking deterministically by ascending stableId16, quantized position, then buildIndex.
    auto rankCandidate = [](const Candidate& a, const Candidate& b) {
        if (a.score != b.score) return a.score > b.score;
        if (a.stableId != b.stableId) return a.stableId < b.stableId;
        if (a.qPos != b.qPos) return a.qPos < b.qPos;
        return a.buildIndex < b.buildIndex;
    };
    if (candidates.size() > kCityLightMaxCount) {
        // Reserve fair per-city headroom while ranking strictly by score within each set,
        // then fill remaining global slots by overall score.
        std::sort(candidates.begin(), candidates.end(), rankCandidate);
        std::array<uint32_t, kCityLightSetCount> keptPerSet{};
        constexpr std::array<uint32_t, kCityLightSetCount> kMinQuota{56u, 36u, 28u};
        std::vector<Candidate> selected;
        selected.reserve(kCityLightMaxCount);
        std::vector<uint8_t> taken(candidates.size(), 0u);
        for (size_t i = 0; i < candidates.size() && selected.size() < kCityLightMaxCount; ++i) {
            const uint32_t set = candidates[i].set;
            if (set < kCityLightSetCount && keptPerSet[set] < kMinQuota[set]) {
                selected.push_back(candidates[i]);
                ++keptPerSet[set];
                taken[i] = 1u;
            }
        }
        for (size_t i = 0; i < candidates.size() && selected.size() < kCityLightMaxCount; ++i) {
            if (!taken[i]) selected.push_back(candidates[i]);
        }
        candidates = std::move(selected);
    }

    // Group kept lights contiguously by set (0, 1, 2) with deterministic intra-set order.
    std::sort(candidates.begin(), candidates.end(), [&](const Candidate& a, const Candidate& b) {
        if (a.set != b.set) return a.set < b.set;
        return rankCandidate(a, b);
    });

    CityPracticalLightTable table{};
    table.cells.assign(kCityLightCellBufferUints, 0xFFFFFFFFu);
    for (uint32_t s = 0; s < kCityLightSetCount; ++s) {
        table.cells[s * 4u + 0u] = 0u;
        table.cells[s * 4u + 1u] = 0u;
        table.cells[s * 4u + 2u] = 0u;
        table.cells[s * 4u + 3u] = 0u;
    }

    table.lights.reserve(std::max<size_t>(candidates.size(), 1u));
    std::array<uint32_t, kCityLightSetCount> setFirst{};
    std::array<uint32_t, kCityLightSetCount> setCount{};
    for (const auto& c : candidates) {
        const uint32_t idx = static_cast<uint32_t>(table.lights.size());
        if (setCount[c.set] == 0u) setFirst[c.set] = idx;
        ++setCount[c.set];
        table.lights.push_back(c.light);
    }
    table.setCounts = setCount;

    // Grid origin & pitch derivation per set (explicit contract):
    //   For each non-empty set s in {0 (Taipei), 1 (Shanghai), 2 (Shenzhen)}:
    //     1. Compute the tight XZ bounding box over all kept lights in set s, padded on every side
    //        by each light's falloff range:
    //          minX = min_i(min(posA.x, posB.x) - range_i), maxX = max_i(max(posA.x, posB.x) + range_i),
    //          minZ = min_i(min(posA.z, posB.z) - range_i), maxZ = max_i(max(posA.z, posB.z) + range_i).
    //     2. Form a uniform square grid of 32x32 cells:
    //          span     = max(maxX - minX, maxZ - minZ, 1.0f)
    //          pitch    = span / 32.0f
    //          invPitch = 1.0f / pitch
    //          originX  = 0.5f * (minX + maxX - span)
    //          originZ  = 0.5f * (minZ + maxZ - span)
    //   Every cell stores up to 4 global light indices ranked by peak windowed irradiance over the
    //   cell's centre and four corners (plus projected light XZ when inside the cell) at ground height,
    //   breaking ties deterministically by ascending stableId16 -> ascending quantized position ->
    //   ascending global light index.
    auto evalPeakIrradianceAt = [](const CityPracticalLight& lt, float px, float py, float pz) -> float {
        const float safeRange = std::max(lt.range, 1e-4f);
        const float abx = lt.posB[0] - lt.posA[0];
        const float aby = lt.posB[1] - lt.posA[1];
        const float abz = lt.posB[2] - lt.posA[2];
        const float ab2 = abx * abx + aby * aby + abz * abz;
        const float l0x = lt.posA[0] - px, l0y = lt.posA[1] - py, l0z = lt.posA[2] - pz;
        const float t = (ab2 > 1e-8f) ? std::clamp(-(l0x * abx + l0y * aby + l0z * abz) / ab2, 0.0f, 1.0f) : 0.0f;
        const float dx = l0x + abx * t, dy = l0y + aby * t, dz = l0z + abz * t;
        const float dist = std::max(std::sqrt(dx * dx + dy * dy + dz * dz), 1e-3f * safeRange);
        if (dist >= safeRange) return 0.0f;
        const float r = dist / safeRange;
        const float r2 = r * r;
        const float win = std::clamp(1.0f - r2 * r2, 0.0f, 1.0f);
        const float softStandOff = std::max(lt.radius, 0.075f * safeRange);
        const float atten = (win * win) / (dist * dist + softStandOff * softStandOff + 1e-5f);
        const float luma = 0.2126f * lt.color[0] + 0.7152f * lt.color[1] + 0.0722f * lt.color[2];
        return luma * atten;
    };

    for (uint32_t s = 0; s < kCityLightSetCount; ++s) {
        const uint32_t count = setCount[s];
        const uint32_t first = setFirst[s];
        if (count == 0u) continue;

        float minX = std::numeric_limits<float>::max(), maxX = std::numeric_limits<float>::lowest();
        float minZ = std::numeric_limits<float>::max(), maxZ = std::numeric_limits<float>::lowest();
        for (uint32_t i = first; i < first + count; ++i) {
            const auto& lt = table.lights[i];
            minX = std::min(minX, std::min(lt.posA[0], lt.posB[0]) - lt.range);
            maxX = std::max(maxX, std::max(lt.posA[0], lt.posB[0]) + lt.range);
            minZ = std::min(minZ, std::min(lt.posA[2], lt.posB[2]) - lt.range);
            maxZ = std::max(maxZ, std::max(lt.posA[2], lt.posB[2]) + lt.range);
        }
        const float span = std::max({maxX - minX, maxZ - minZ, 1.0f});
        const float pitch = span / static_cast<float>(kCityLightGridDim);
        const float invPitch = 1.0f / pitch;
        const float originX = 0.5f * (minX + maxX - span);
        const float originZ = 0.5f * (minZ + maxZ - span);

        table.cells[s * 4u + 0u] = (first & 0xFFFFu) | ((count & 0xFFFFu) << 16u);
        table.cells[s * 4u + 1u] = std::bit_cast<uint32_t>(originX);
        table.cells[s * 4u + 2u] = std::bit_cast<uint32_t>(originZ);
        table.cells[s * 4u + 3u] = std::bit_cast<uint32_t>(invPitch);

        struct CellRank {
            float rank = 0.0f;
            uint16_t stableId = 0;
            std::array<int32_t, 3> qPos{};
            uint32_t globalIdx = 0;
        };
        std::vector<CellRank> ranked;
        ranked.reserve(count);

        for (uint32_t cz = 0; cz < kCityLightGridDim; ++cz) {
            const float z0 = originZ + static_cast<float>(cz) * pitch;
            const float z1 = z0 + pitch;
            const float zMid = 0.5f * (z0 + z1);
            for (uint32_t cx = 0; cx < kCityLightGridDim; ++cx) {
                const float x0 = originX + static_cast<float>(cx) * pitch;
                const float x1 = x0 + pitch;
                const float xMid = 0.5f * (x0 + x1);
                ranked.clear();
                for (uint32_t i = first; i < first + count; ++i) {
                    const auto& lt = table.lights[i];
                    // Quick AABB reject in XZ
                    const float lMinX = std::min(lt.posA[0], lt.posB[0]) - lt.range;
                    const float lMaxX = std::max(lt.posA[0], lt.posB[0]) + lt.range;
                    const float lMinZ = std::min(lt.posA[2], lt.posB[2]) - lt.range;
                    const float lMaxZ = std::max(lt.posA[2], lt.posB[2]) + lt.range;
                    if (lMaxX < x0 || lMinX > x1 || lMaxZ < z0 || lMinZ > z1) continue;

                    // Ground height for this set's decks/streets is y = 0.0 in set space.
                    constexpr float kGroundY = 0.0f;
                    float peak = 0.0f;
                    peak = std::max(peak, evalPeakIrradianceAt(lt, xMid, kGroundY, zMid));
                    peak = std::max(peak, evalPeakIrradianceAt(lt, x0, kGroundY, z0));
                    peak = std::max(peak, evalPeakIrradianceAt(lt, x1, kGroundY, z0));
                    peak = std::max(peak, evalPeakIrradianceAt(lt, x0, kGroundY, z1));
                    peak = std::max(peak, evalPeakIrradianceAt(lt, x1, kGroundY, z1));
                    // Also check clamped closest XZ inside the cell so small-range fixtures centred
                    // within a cell are never dropped between the centre and corners.
                    const float lx = std::clamp(0.5f * (lt.posA[0] + lt.posB[0]), x0, x1);
                    const float lz = std::clamp(0.5f * (lt.posA[2] + lt.posB[2]), z0, z1);
                    peak = std::max(peak, evalPeakIrradianceAt(lt, lx, kGroundY, lz));
                    if (peak <= 0.0f) continue;

                    ranked.push_back(CellRank{peak, candidates[i].stableId, candidates[i].qPos, i});
                }
                std::sort(ranked.begin(), ranked.end(), [](const CellRank& a, const CellRank& b) {
                    if (a.rank != b.rank) return a.rank > b.rank;
                    if (a.stableId != b.stableId) return a.stableId < b.stableId;
                    if (a.qPos != b.qPos) return a.qPos < b.qPos;
                    return a.globalIdx < b.globalIdx;
                });
                uint32_t packed = 0xFFFFFFFFu;
                for (uint32_t k = 0; k < 4u && k < ranked.size(); ++k) {
                    packed &= ~(0xFFu << (k * 8u));
                    packed |= (ranked[k].globalIdx & 0xFFu) << (k * 8u);
                }
                const uint32_t cellOffset = kCityLightHeaderUints
                                          + s * (kCityLightGridDim * kCityLightGridDim)
                                          + cz * kCityLightGridDim + cx;
                table.cells[cellOffset] = packed;
            }
        }
    }

    if (table.lights.empty()) {
        table.lights.push_back(CityPracticalLight{});
    }
    return table;
}

std::vector<HorizonSector> buildTaipeiHorizonSectors(
    const Bmesh& relief,
    const CityModuleLayout& existingLayout,
    const Bmesh& authoredTaipei)
{
    std::vector<HorizonSector> out;
    if (relief.vertices.empty() || relief.indices.size() < 3u) return out;

    // Taipei kit-local metre frame (world = local * 0.08 + (18.5, 0, 60)).
    // Sanctuary terrace world (0, 2.63, 5.5) -> kit-local (-231.25, 32.875, -681.25) m.
    constexpr float kSanctuaryX = -231.25f;
    constexpr float kSanctuaryZ = -681.25f;
    constexpr float kMinSanctuaryDist = 1600.0f;
    constexpr float kMaxSanctuaryDist = 7200.0f;
    constexpr float kMinTaipei101Dist = 1250.0f;
    constexpr float kMaxTaipei101Dist = 6800.0f;
    constexpr float kInnerTierMaxDist = 4000.0f;
    constexpr float kGridExtent = 8000.0f; // [-8000, +8000] m

    // 1. 64x64 2D triangle acceleration grid over [-8000, +8000] m for exact relief barycentric sampling.
    constexpr int kTriGridN = 64;
    constexpr float kTriCell = (2.0f * kGridExtent) / float(kTriGridN);
    std::vector<std::vector<uint32_t>> triCells(size_t(kTriGridN * kTriGridN));
    const uint32_t numReliefTris = static_cast<uint32_t>(relief.indices.size() / 3u);
    auto triCellCoord = [&](float v) noexcept -> int {
        return std::clamp(int(std::floor((v + kGridExtent) / kTriCell)), 0, kTriGridN - 1);
    };
    for (uint32_t t = 0; t < numReliefTris; ++t) {
        const auto& v0 = relief.vertices[relief.indices[t * 3u + 0u]].positionMaterial;
        const auto& v1 = relief.vertices[relief.indices[t * 3u + 1u]].positionMaterial;
        const auto& v2 = relief.vertices[relief.indices[t * 3u + 2u]].positionMaterial;
        const float minX = std::min({v0[0], v1[0], v2[0]});
        const float maxX = std::max({v0[0], v1[0], v2[0]});
        const float minZ = std::min({v0[2], v1[2], v2[2]});
        const float maxZ = std::max({v0[2], v1[2], v2[2]});
        if (maxX < -kGridExtent || minX > kGridExtent || maxZ < -kGridExtent || minZ > kGridExtent) continue;
        const int cx0 = triCellCoord(minX), cx1 = triCellCoord(maxX);
        const int cz0 = triCellCoord(minZ), cz1 = triCellCoord(maxZ);
        for (int cz = cz0; cz <= cz1; ++cz) {
            for (int cx = cx0; cx <= cx1; ++cx) {
                triCells[size_t(cz * kTriGridN + cx)].push_back(t);
            }
        }
    }

    auto sampleReliefY = [&](float px, float pz, float& outY) noexcept -> bool {
        if (px < -kGridExtent || px > kGridExtent || pz < -kGridExtent || pz > kGridExtent) return false;
        const int cx = triCellCoord(px), cz = triCellCoord(pz);
        const auto& list = triCells[size_t(cz * kTriGridN + cx)];
        bool hit = false;
        float bestY = -1e20f;
        for (const uint32_t t : list) {
            const auto& a = relief.vertices[relief.indices[t * 3u + 0u]].positionMaterial;
            const auto& b = relief.vertices[relief.indices[t * 3u + 1u]].positionMaterial;
            const auto& c = relief.vertices[relief.indices[t * 3u + 2u]].positionMaterial;
            const float v0x = b[0] - a[0], v0z = b[2] - a[2];
            const float v1x = c[0] - a[0], v1z = c[2] - a[2];
            const float det = v0x * v1z - v1x * v0z;
            if (std::abs(det) < 1e-6f) continue;
            const float invDet = 1.0f / det;
            const float dx = px - a[0], dz = pz - a[2];
            const float u = (dx * v1z - v1x * dz) * invDet;
            const float v = (v0x * dz - dx * v0z) * invDet;
            const float w = 1.0f - u - v;
            if (u >= -1e-4f && v >= -1e-4f && w >= -1e-4f) {
                const float y = w * a[1] + u * b[1] + v * c[1];
                if (!hit || y > bestY) { bestY = y; hit = true; }
            }
        }
        if (hit) outY = bestY;
        return hit;
    };

    // 2. 160x160 occupancy mask (100 m cells) from existing kit-2 placements + remaining hero parts 2/3/4.
    constexpr int kOccN = 160;
    constexpr float kOccCell = (2.0f * kGridExtent) / float(kOccN);
    constexpr float kOccPad = 140.0f;
    std::vector<uint8_t> occupied(size_t(kOccN * kOccN), 0u);
    auto occCoord = [&](float v) noexcept -> int {
        return std::clamp(int(std::floor((v + kGridExtent) / kOccCell)), 0, kOccN - 1);
    };
    auto markDisk = [&](float x, float z, float radius) {
        if (x + radius < -kGridExtent || x - radius > kGridExtent ||
            z + radius < -kGridExtent || z - radius > kGridExtent) return;
        const int x0 = occCoord(x - radius), x1 = occCoord(x + radius);
        const int z0 = occCoord(z - radius), z1 = occCoord(z + radius);
        const float r2 = radius * radius;
        for (int iz = z0; iz <= z1; ++iz) {
            const float cz = -kGridExtent + (float(iz) + 0.5f) * kOccCell;
            for (int ix = x0; ix <= x1; ++ix) {
                const float cx = -kGridExtent + (float(ix) + 0.5f) * kOccCell;
                const float dx = cx - x, dz = cz - z;
                if (dx * dx + dz * dz <= r2) occupied[size_t(iz * kOccN + ix)] = 1u;
            }
        }
    };
    for (const auto& p : existingLayout.placements) {
        if (p.kit != 2u) continue;
        markDisk(p.center[0], p.center[2], p.radius + kOccPad);
    }
    for (const auto& sub : authoredTaipei.submeshes) {
        if (sub.part != 2u && sub.part != 3u && sub.part != 4u) continue;
        for (uint32_t i = 0; i < sub.vertexCount; ++i) {
            const auto& pos = authoredTaipei.vertices[sub.firstVertex + i].positionMaterial;
            markDisk(pos[0], pos[2], kOccPad);
        }
    }
    auto isOccupied = [&](float x, float z) noexcept -> bool {
        if (x < -kGridExtent || x > kGridExtent || z < -kGridExtent || z > kGridExtent) return true;
        return occupied[size_t(occCoord(z) * kOccN + occCoord(x))] != 0u;
    };

    // 3. Emit stepped closed 6-face urban silhouette blocks into 8 compass sectors x 2 detail tiers.
    // Zero coplanar faces: when an upper setback tier is added, the lower roof is emitted as 4
    // non-overlapping perimeter strips framing the setback footprint.
    constexpr uint32_t kNumSectors = 8u;
    constexpr uint32_t kNumTiers = 2u;
    struct Bucket {
        ModuleBuilder builder{kHorizonSilhouette, {}};
        uint32_t blockCount = 0u;
    };
    std::array<std::array<Bucket, kNumTiers>, kNumSectors> buckets{};

    auto emitClosedBlock = [](ModuleBuilder& mb, uint32_t wallMat,
                              float cx, float cz, float w, float d,
                              float bottom, float top, bool setback,
                              float topW, float topD, float upperTop) {
        constexpr uint32_t kCapMat = 2u; // Dark matte concrete/stone roofs & undersides (zero upward glow).
        const float hw = 0.5f * w, hd = 0.5f * d;
        const std::array<Point, 4> a{
            Point{cx - hw, bottom, cz - hd}, Point{cx - hw, bottom, cz + hd},
            Point{cx + hw, bottom, cz + hd}, Point{cx + hw, bottom, cz - hd}};
        const std::array<Point, 4> b{
            Point{cx - hw, top, cz - hd}, Point{cx - hw, top, cz + hd},
            Point{cx + hw, top, cz + hd}, Point{cx + hw, top, cz - hd}};
        // Underside (outward -Y) and 4 vertical perimeter walls.
        mb.quad(kCapMat, a[3], a[2], a[1], a[0]);
        for (size_t i = 0; i < 4; ++i) {
            const size_t j = (i + 1u) % 4u;
            mb.quad(wallMat, a[i], a[j], b[j], b[i]);
        }
        if (!setback) {
            mb.quad(kCapMat, b[0], b[1], b[2], b[3]);
            return;
        }
        const float uhw = 0.5f * topW, uhd = 0.5f * topD;
        // 4 non-overlapping lower roof perimeter strips around [cx-uhw, cx+uhw] x [cz-uhd, cz+uhd].
        mb.quad(kCapMat, {cx - hw, top, cz - hd}, {cx - hw, top, cz + hd},
                         {cx - uhw, top, cz + hd}, {cx - uhw, top, cz - hd});
        mb.quad(kCapMat, {cx + uhw, top, cz - hd}, {cx + uhw, top, cz + hd},
                         {cx + hw, top, cz + hd}, {cx + hw, top, cz - hd});
        mb.quad(kCapMat, {cx - uhw, top, cz - hd}, {cx - uhw, top, cz - uhd},
                         {cx + uhw, top, cz - uhd}, {cx + uhw, top, cz - hd});
        mb.quad(kCapMat, {cx - uhw, top, cz + uhd}, {cx - uhw, top, cz + hd},
                         {cx + uhw, top, cz + hd}, {cx + uhw, top, cz + uhd});
        // Upper setback tier walls + roof cap (starts flush at y = top with zero coplanar interior floor).
        const std::array<Point, 4> u0{
            Point{cx - uhw, top, cz - uhd}, Point{cx - uhw, top, cz + uhd},
            Point{cx + uhw, top, cz + uhd}, Point{cx + uhw, top, cz - uhd}};
        const std::array<Point, 4> u1{
            Point{cx - uhw, upperTop, cz - uhd}, Point{cx - uhw, upperTop, cz + uhd},
            Point{cx + uhw, upperTop, cz + uhd}, Point{cx + uhw, upperTop, cz - uhd}};
        for (size_t i = 0; i < 4; ++i) {
            const size_t j = (i + 1u) % 4u;
            mb.quad(wallMat, u0[i], u0[j], u1[j], u1[i]);
        }
        mb.quad(kCapMat, u1[0], u1[1], u1[2], u1[3]);
    };

    constexpr float kStep = 230.0f;
    constexpr int kHalfSteps = 30; // [-6900, +6900] m
    constexpr float kRadToDeg = 57.295779513f;
    for (int gz = -kHalfSteps; gz <= kHalfSteps; ++gz) {
        for (int gx = -kHalfSteps; gx <= kHalfSteps; ++gx) {
            const uint32_t cellSeed = mixBits(
                static_cast<uint32_t>(gx + 4096) * 73856093u ^
                static_cast<uint32_t>(gz + 4096) * 19349663u ^ 0x24200001u);
            auto unitHash = [&](uint32_t salt) noexcept -> float {
                return float(mixBits(cellSeed ^ salt) & 0xFFFFu) / 65535.0f;
            };
            const float cx = float(gx) * kStep + (unitHash(0x11u) - 0.5f) * 104.0f;
            const float cz = float(gz) * kStep + (unitHash(0x22u) - 0.5f) * 104.0f;

            const float r101 = std::hypot(cx, cz);
            const float rSanc = std::hypot(cx - kSanctuaryX, cz - kSanctuaryZ);
            if (r101 < kMinTaipei101Dist || r101 > kMaxTaipei101Dist) continue;
            if (rSanc < kMinSanctuaryDist || rSanc > kMaxSanctuaryDist) continue;

            // Feather outer urban density organically into the foothills.
            const float rNorm = std::clamp((r101 - 3200.0f) / (kMaxTaipei101Dist - 3200.0f), 0.0f, 1.0f);
            const float keepProb = std::lerp(0.86f, 0.34f, rNorm);
            if (unitHash(0x33u) > keepProb) continue;

            const float w = std::lerp(62.0f, 128.0f, unitHash(0x44u));
            const float d = std::lerp(56.0f, 122.0f, unitHash(0x55u));
            const float hw = 0.5f * w, hd = 0.5f * d;

            // Enforce minimum exclusion radii on all 4 footprint corners too.
            const std::array<Vec2, 5> samplePts{{
                {cx, cz}, {cx - hw, cz - hd}, {cx - hw, cz + hd}, {cx + hw, cz + hd}, {cx + hw, cz - hd}}};
            bool blocked = false;
            float minY = 1e20f, maxY = -1e20f;
            for (const auto& pt : samplePts) {
                if (std::hypot(pt[0], pt[1]) < kMinTaipei101Dist ||
                    std::hypot(pt[0] - kSanctuaryX, pt[1] - kSanctuaryZ) < kMinSanctuaryDist ||
                    isOccupied(pt[0], pt[1])) {
                    blocked = true;
                    break;
                }
                float hY = 0.0f;
                if (!sampleReliefY(pt[0], pt[1], hY)) { blocked = true; break; }
                minY = std::min(minY, hY);
                maxY = std::max(maxY, hY);
            }
            if (blocked) continue;
            const float slopeSpan = maxY - minY;
            if (maxY > 14.0f || slopeSpan > 8.0f) continue;

            // Datum: legacy blocks sit at kit-local -11.25 m; submerge below lowest corner by >= 14 m or slope + 8 m.
            const float bottom = minY - std::max(14.0f, slopeSpan + 8.0f);
            const float hTaper = 1.0f - std::clamp((r101 - kMinTaipei101Dist) / (kMaxTaipei101Dist - kMinTaipei101Dist), 0.0f, 1.0f);
            const float hLo = std::lerp(13.0f, 28.0f, hTaper);
            const float hHi = std::lerp(32.0f, 78.0f, hTaper);
            const float hRand = unitHash(0x66u);
            const float totalH = std::lerp(hLo, hHi, hRand * hRand);
            const float top = maxY + totalH;

            const float matRoll = unitHash(0x77u);
            const uint32_t wallMat = matRoll < 0.50f ? 13u : (matRoll < 0.80f ? 14u : 5u);
            const bool setback = (totalH > 44.0f && w > 72.0f && d > 72.0f && unitHash(0x88u) < 0.55f);
            const float lowerTop = setback ? (maxY + totalH * 0.68f) : top;
            const float topW = w * std::lerp(0.54f, 0.68f, unitHash(0x99u));
            const float topD = d * std::lerp(0.54f, 0.68f, unitHash(0xAAu));

            // Sector 0..7 around Taipei 101 (+Z = 0 deg, clockwise toward +X).
            float deg = std::atan2(cx, cz) * kRadToDeg;
            if (deg < 0.0f) deg += 360.0f;
            const uint32_t sectorIdx = std::min<uint32_t>(kNumSectors - 1u, static_cast<uint32_t>(deg / 45.0f));
            const uint32_t tier = (r101 < kInnerTierMaxDist) ? 0u : 1u;

            auto& bucket = buckets[sectorIdx][tier];
            emitClosedBlock(bucket.builder, wallMat, cx, cz, w, d, bottom, lowerTop, setback, topW, topD, top);
            ++bucket.blockCount;
        }
    }

    for (uint32_t sIdx = 0; sIdx < kNumSectors; ++sIdx) {
        for (uint32_t tier = 0; tier < kNumTiers; ++tier) {
            auto& bucket = buckets[sIdx][tier];
            if (bucket.blockCount == 0u) continue;
            Bmesh mesh = bucket.builder.finish();
            std::string err;
            if (!validateBmesh(mesh, &err, BmeshValidationOptions{true})) continue;
            HorizonSector sec{};
            sec.center = {
                0.5f * (mesh.bounds[0] + mesh.bounds[3]),
                0.5f * (mesh.bounds[1] + mesh.bounds[4]),
                0.5f * (mesh.bounds[2] + mesh.bounds[5])};
            sec.radius = 0.5f * std::hypot(
                mesh.bounds[3] - mesh.bounds[0],
                mesh.bounds[4] - mesh.bounds[1],
                mesh.bounds[5] - mesh.bounds[2]);
            sec.kit = 2u;
            sec.sectorIndex = sIdx;
            sec.tier = tier;
            sec.blockCount = bucket.blockCount;
            sec.seed = mixBits(0x140000u ^ (sIdx << 4u) ^ tier);
            sec.mesh = std::move(mesh);
            out.push_back(std::move(sec));
        }
    }
    return out;
}

std::vector<MediaFacadeMount> buildCityMediaFacades(uint32_t kit, const Bmesh& authored) {
    std::vector<MediaFacadeMount> out;
    if (authored.proceduralFallback || authored.vertices.empty() || authored.submeshes.empty()) return out;

    // Exact per-city asset CRC gates (rejects legacy kits, fallbacks, or swapped meshes).
    constexpr uint32_t kShanghaiCrc = 0xfe02db70u;
    constexpr uint32_t kShenzhenCrc = 0x300082cdu;
    constexpr uint32_t kTaipeiCrc   = 0x252bd557u;
    const uint32_t expectedCrc = (kit == 0u) ? kShanghaiCrc : (kit == 1u ? kShenzhenCrc : (kit == 2u ? kTaipeiCrc : 0u));
    if (expectedCrc == 0u || authored.sourcePayloadCrc != expectedCrc) return out;

    const float scale = (kit == 2u) ? 0.08f : 1.0f;
    const float originX = (kit == 2u) ? 18.5f : 0.0f;
    const float originZ = (kit == 2u) ? 60.0f : 0.0f;
    const float invScale = 1.0f / scale;

    struct AnchorSpec {
        float x0, x1, z0, z1, yLo, yHi; // World units
        int nzSign;                     // -1 (-Z facing) or +1 (+Z facing)
        float offsetWorld;              // Proud display offset in world units
        uint8_t phaseSeed;
    };
    std::vector<AnchorSpec> specs;
    if (kit == 0u) {
        // Shanghai Lujiazui flanks (clear of Oriental Pearl, SWFC, and police helicopter).
        specs = {
            {-33.0f, -21.0f, 69.0f, 76.0f, 10.5f, 14.8f, -1, 0.10f, 37u},
            { 30.0f,  42.0f, 71.0f, 78.0f, 12.2f, 16.5f, -1, 0.10f, 149u},
        };
    } else if (kit == 1u) {
        // Shenzhen Bay skyline flanking the hero eVTOL (strictly above viaduct & clear of refueling pass).
        specs = {
            {-24.0f, -13.0f, 56.0f, 63.0f, 15.0f, 19.8f, -1, 0.12f, 23u},
            { 27.0f,  39.0f, 73.0f, 81.0f, 23.0f, 28.5f, -1, 0.12f, 113u},
            { 40.0f,  53.0f, 61.0f, 67.0f, 13.5f, 18.2f, -1, 0.12f, 211u},
        };
    } else {
        // Taipei Xinyi surviving planar hero towers:
        // Terrace-return -Z west flank & Crown-orbit +Z east tower (Tier 1 bay strictly right of vertical spine).
        specs = {
            {-24.5f, -19.5f, 49.5f, 52.0f, 11.5f, 15.2f, -1, 0.12f, 61u},
            { 33.92f, 36.45f, 45.4f, 46.6f,  6.65f,  9.75f, +1, 0.08f, 193u},
        };
    }

    auto toWorld = [&](const BmeshVertex& v) noexcept -> Point {
        return {originX + v.positionMaterial[0] * scale,
                v.positionMaterial[1] * scale,
                originZ + v.positionMaterial[2] * scale};
    };
    auto toLocal = [&](float wx, float wy, float wz) noexcept -> Point {
        return {(wx - originX) * invScale, wy * invScale, (wz - originZ) * invScale};
    };

    auto pushDisplayQuad = [](ModuleBuilder& mb, uint32_t mat,
                              Point a, Point b, Point c, Point d,
                              float uA, float uB, float uC, float uD,
                              float vA, float vB, float vC, float vD) {
        auto& surface = mb.surfaces[{mb.part, mat, 0u, 0u}];
        const uint32_t first = static_cast<uint32_t>(surface.vertices.size());
        const Point tangent = unit(subtract(b, a));
        const Point normal = unit(cross(subtract(b, a), subtract(c, a)));
        const std::array<Point, 4> pos{a, b, c, d};
        const std::array<float, 4> us{uA, uB, uC, uD};
        const std::array<float, 4> vs{vA, vB, vC, vD};
        for (size_t i = 0; i < 4; ++i) {
            BmeshVertex v{};
            std::copy_n(pos[i].begin(), 3, v.positionMaterial);
            std::copy_n(normal.begin(), 3, v.normalPart);
            std::copy_n(tangent.begin(), 3, v.tangentSign);
            v.positionMaterial[3] = static_cast<float>(mat);
            v.normalPart[3] = static_cast<float>(mb.part);
            v.tangentSign[3] = 1.0f;
            v.uvThicknessRoughness[0] = us[i];
            v.uvThicknessRoughness[1] = vs[i];
            v.uvThicknessRoughness[2] = 0.015f;
            v.uvThicknessRoughness[3] = 0.14f;
            surface.vertices.push_back(v);
        }
        for (uint32_t idx : {0u, 1u, 2u, 0u, 2u, 3u}) surface.indices.push_back(first + idx);
    };

    for (const auto& sp : specs) {
        // Step 1: Walk authored.submeshes ONLY to find strictly planar curtain-wall faces (dot > 0.95).
        struct TriInfo {
            std::array<Point, 3> p;
            float nx = 0.0f;
            float nz = 0.0f;
            float area = 0.0f;
        };
        std::map<int, std::vector<TriInfo>> buckets;
        for (const auto& sub : authored.submeshes) {
            if ((sub.part != 3u && sub.part != 4u) ||
                (sub.material != 5u && sub.material != 13u && sub.material != 14u)) continue;
            for (uint32_t j = 0; j < sub.indexCount; j += 3u) {
                const auto& va = authored.vertices[authored.indices[sub.firstIndex + j + 0u]];
                const auto& vb = authored.vertices[authored.indices[sub.firstIndex + j + 1u]];
                const auto& vc = authored.vertices[authored.indices[sub.firstIndex + j + 2u]];
                const Point pa = toWorld(va), pb = toWorld(vb), pc = toWorld(vc);
                const Point e1 = subtract(pb, pa), e2 = subtract(pc, pa);
                const Point fn = cross(e1, e2);
                const float fl = std::sqrt(fn[0] * fn[0] + fn[1] * fn[1] + fn[2] * fn[2]);
                if (fl < 1e-5f) continue;
                const float snx = (va.normalPart[0] + vb.normalPart[0] + vc.normalPart[0]) * (1.0f / 3.0f);
                const float snz = (va.normalPart[2] + vb.normalPart[2] + vc.normalPart[2]) * (1.0f / 3.0f);
                if (snz * float(sp.nzSign) < 0.95f || std::abs(fn[2]) / fl < 0.95f) continue;
                const float cx = (pa[0] + pb[0] + pc[0]) * (1.0f / 3.0f);
                const float cz = (pa[2] + pb[2] + pc[2]) * (1.0f / 3.0f);
                if (cx < sp.x0 || cx > sp.x1 || cz < sp.z0 || cz > sp.z1) continue;
                const float ty0 = std::min({pa[1], pb[1], pc[1]});
                const float ty1 = std::max({pa[1], pb[1], pc[1]});
                if (ty1 < sp.yLo || ty0 > sp.yHi) continue;
                const int key = int(std::lround(cz / 0.30f));
                buckets[key].push_back(TriInfo{{pa, pb, pc}, snx, snz, 0.5f * fl});
            }
        }
        if (buckets.empty()) continue;

        // Step 2: Select dominant coplanar wall plane, fit its exact XZ normal (handles slightly rotated hero towers),
        // and inset strictly inside both the wall bounds and the spec's unobstructed bay [sp.x0, sp.x1].
        int bestKey = buckets.begin()->first;
        float bestArea = -1.0f;
        for (const auto& [k, list] : buckets) {
            float sum = 0.0f;
            for (const auto& ti : list) sum += ti.area;
            if (sum > bestArea) { bestArea = sum; bestKey = k; }
        }
        const auto& wallTris = buckets[bestKey];
        float bx0 = 1e20f, bx1 = -1e20f, by0 = 1e20f, by1 = -1e20f;
        float sumNx = 0.0f, sumNz = 0.0f;
        for (const auto& ti : wallTris) {
            sumNx += ti.nx * ti.area;
            sumNz += ti.nz * ti.area;
            for (const auto& p : ti.p) {
                bx0 = std::min(bx0, p[0]); bx1 = std::max(bx1, p[0]);
                by0 = std::min(by0, p[1]); by1 = std::max(by1, p[1]);
            }
        }
        const float nLen = std::hypot(sumNx, sumNz);
        if (nLen < 1e-4f) continue;
        const float wnx = sumNx / nLen;
        const float wnz = sumNz / nLen;
        float dPlane = -1e20f;
        for (const auto& ti : wallTris) {
            for (const auto& p : ti.p) {
                dPlane = std::max(dPlane, p[0] * wnx + p[2] * wnz);
            }
        }
        const float inset = std::max(0.35f, 0.12f * (bx1 - bx0));
        const float fx0 = std::max(sp.x0, bx0 + inset);
        const float fx1 = std::min(sp.x1, bx1 - inset);
        const float fy0 = std::max(sp.yLo, by0 + 0.4f);
        const float fy1 = std::min(sp.yHi, by1 - 0.6f);
        if (fx1 - fx0 < 1.5f || fy1 - fy0 < 1.5f) continue;

        // Step 3: Protruding mullion/fin sweep narrowed strictly to authored building parts (sub.part <= 8).
        float dFront = dPlane;
        for (const auto& sub : authored.submeshes) {
            if (sub.part > 8u) continue;
            for (uint32_t j = 0; j < sub.indexCount; j += 3u) {
                const Point pa = toWorld(authored.vertices[authored.indices[sub.firstIndex + j + 0u]]);
                const Point pb = toWorld(authored.vertices[authored.indices[sub.firstIndex + j + 1u]]);
                const Point pc = toWorld(authored.vertices[authored.indices[sub.firstIndex + j + 2u]]);
                const float tx0 = std::min({pa[0], pb[0], pc[0]}), tx1 = std::max({pa[0], pb[0], pc[0]});
                const float ty0 = std::min({pa[1], pb[1], pc[1]}), ty1 = std::max({pa[1], pb[1], pc[1]});
                if (tx1 < fx0 || tx0 > fx1 || ty1 < fy0 || ty0 > fy1) continue;
                const float dMax = std::max({pa[0] * wnx + pa[2] * wnz,
                                             pb[0] * wnx + pb[2] * wnz,
                                             pc[0] * wnx + pc[2] * wnz});
                if (dMax <= dPlane + 1.5f && dMax > dFront) dFront = dMax;
            }
        }

        // Step 4: Build closed 6-face bezel hugging the exact fitted plane (rear slightly embedded at dPlane - 0.04)
        // plus aspect-correct front display quad.
        const float dDisp = dFront + sp.offsetWorld;
        const float dBack = dPlane - 0.04f;
        auto zAt = [&](float wx, float d) noexcept -> float { return (d - wx * wnx) / wnz; };
        const float z0Disp = zAt(fx0, dDisp), z1Disp = zAt(fx1, dDisp);
        const float z0Back = zAt(fx0, dBack), z1Back = zAt(fx1, dBack);
        const float z0Lo = (sp.nzSign < 0) ? z0Disp : z0Back;
        const float z0Hi = (sp.nzSign < 0) ? z0Back : z0Disp;
        const float z1Lo = (sp.nzSign < 0) ? z1Disp : z1Back;
        const float z1Hi = (sp.nzSign < 0) ? z1Back : z1Disp;
        const float spanW = std::hypot(fx1 - fx0, z1Disp - z0Disp);
        const float aspect = std::clamp(spanW / (fy1 - fy0), 0.5f, 3.98f);
        const uint8_t aspectByte = static_cast<uint8_t>(std::clamp<int>(int(std::lround(aspect * 64.0f)), 32, 255));

        ModuleBuilder mb{kMediaFacadeBand, {}};
        const Point p000 = toLocal(fx0, fy0, z0Lo);
        const Point p001 = toLocal(fx0, fy0, z0Hi);
        const Point p101 = toLocal(fx1, fy0, z1Hi);
        const Point p100 = toLocal(fx1, fy0, z1Lo);
        const Point p010 = toLocal(fx0, fy1, z0Lo);
        const Point p011 = toLocal(fx0, fy1, z0Hi);
        const Point p111 = toLocal(fx1, fy1, z1Hi);
        const Point p110 = toLocal(fx1, fy1, z1Lo);

        // Bottom (-Y), Top (+Y), West (-X), East (+X) dark anodized bezel sides (mat 11).
        mb.quad(11u, p100, p101, p001, p000);
        mb.quad(11u, p010, p011, p111, p110);
        mb.quad(11u, p000, p001, p011, p010);
        mb.quad(11u, p101, p100, p110, p111);
        if (sp.nzSign < 0) {
            // Front display face at zLo (-Z outward): viewer-left = fx0 (u=0), viewer-right = fx1 (u=aspect).
            pushDisplayQuad(mb, 2u, p100, p000, p010, p110, aspect, 0.0f, 0.0f, aspect, 0.0f, 0.0f, 1.0f, 1.0f);
            // Rear backing face at zHi (+Z outward).
            mb.quad(11u, p001, p101, p111, p011);
        } else {
            // Front display face at zHi (+Z outward): viewer-left = fx1 (u=0), viewer-right = fx0 (u=aspect).
            pushDisplayQuad(mb, 2u, p001, p101, p111, p011, aspect, 0.0f, 0.0f, aspect, 0.0f, 0.0f, 1.0f, 1.0f);
            // Rear backing face at zLo (-Z outward).
            mb.quad(11u, p100, p000, p010, p110);
        }

        Bmesh mesh = mb.finish();
        std::string err;
        if (!validateBmesh(mesh, &err, BmeshValidationOptions{true})) continue;
        MediaFacadeMount mount{};
        mount.center = {
            0.5f * (mesh.bounds[0] + mesh.bounds[3]),
            0.5f * (mesh.bounds[1] + mesh.bounds[4]),
            0.5f * (mesh.bounds[2] + mesh.bounds[5])};
        mount.radius = 0.5f * std::hypot(
            mesh.bounds[3] - mesh.bounds[0],
            mesh.bounds[4] - mesh.bounds[1],
            mesh.bounds[5] - mesh.bounds[2]);
        mount.kit = kit;
        mount.aspectByte = aspectByte;
        mount.phaseSeed = sp.phaseSeed;
        mount.mesh = std::move(mesh);
        out.push_back(std::move(mount));
    }
    return out;
}

namespace {
// Enforce strict UV-island safety for PBR texture slices used by Phase 3 builders:
// - mat 9 (OrchidRubyLabellum): u in [0.02, 0.07], v in [0.80, 0.92] (throat_mask == 0 for any V-flip)
// - mat 12 (PolishedSteel / ObsidianMirrorStele): u,v in [0.15, 0.85] (clear of vernier border ticks)
void clampProceduralMaterialUvs(Bmesh& mesh) noexcept {
    for (auto& v : mesh.vertices) {
        const uint32_t mat = static_cast<uint32_t>(std::lround(v.positionMaterial[3]));
        const float u01 = std::clamp(v.uvThicknessRoughness[0], 0.0f, 1.0f);
        const float v01 = std::clamp(v.uvThicknessRoughness[1], 0.0f, 1.0f);
        if (mat == 9u) {
            v.uvThicknessRoughness[0] = 0.02f + u01 * 0.05f;
            v.uvThicknessRoughness[1] = 0.80f + v01 * 0.12f;
        } else if (mat == 12u) {
            v.uvThicknessRoughness[0] = 0.15f + u01 * 0.70f;
            v.uvThicknessRoughness[1] = 0.15f + v01 * 0.70f;
        }
    }
}

void addWakeRibbonSegment(
    ModuleBuilder& b, uint32_t mat,
    float x0, float z0, float w0,
    float x1, float z1, float w1,
    float yBot, float yTop) {
    const float hw0 = w0 * 0.5f, hw1 = w1 * 0.5f;
    // Four corners at z0 (near stern, larger z) and z1 (trailing, smaller z)
    // Ring order matches ModuleBuilder::loft: (-x,-z), (-x,+z), (+x,+z), (+x,-z) for outward normals.
    const std::array<Point, 4> bot{{
        {x1 - hw1, yBot, z1},
        {x0 - hw0, yBot, z0},
        {x0 + hw0, yBot, z0},
        {x1 + hw1, yBot, z1}}};
    const std::array<Point, 4> top{{
        {x1 - hw1, yTop, z1},
        {x0 - hw0, yTop, z0},
        {x0 + hw0, yTop, z0},
        {x1 + hw1, yTop, z1}}};
    b.quad(mat, bot[3], bot[2], bot[1], bot[0]);
    b.quad(mat, top[0], top[1], top[2], top[3]);
    for (size_t i = 0; i < 4; ++i) {
        const size_t j = (i + 1) % 4;
        b.quad(mat, bot[i], bot[j], top[j], top[i]);
    }
}

float smoothstep01(float edge0, float edge1, float x) noexcept {
    if (edge1 <= edge0) return x >= edge1 ? 1.0f : 0.0f;
    const float t = std::clamp((x - edge0) / (edge1 - edge0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}
} // namespace

Bmesh buildHuangpuVessel() {
    // 2-deck Pudong-style illuminated night-cruise excursion vessel (+Z forward, waterline y=0).
    // Dimensions: L=6.40 (z in [-3.20, +3.20]), B=2.00 (x in [-1.00, +1.00]), H=2.25 above waterline.
    // 7 submeshes: mat 0 (steel hull), 6 (stbd green), 8 (gold trim), 11 (white decks),
    //              12 (smoked glass), 15 (warm saloon windows), 16 (port/masthead beacon).
    ModuleBuilder b{kHuangpuVessel, {}};
    // Tapered dark steel hull (mat 0) + flared raked bow.
    b.loft(0u, {0.0f, -0.15f, 1.56f, 5.10f, -0.15f}, {0.0f, -0.05f, 2.00f, 5.70f, 0.42f});
    b.loft(0u, {0.0f, 2.55f, 1.38f, 0.80f, -0.15f}, {0.0f, 2.85f, 0.64f, 0.70f, 0.42f});
    // Brushed gold sheer belt & upper pavilion cornice (mat 8).
    b.box(8u, 0.0f, -0.05f, 2.00f, 5.66f, 0.42f, 0.54f);
    b.box(8u, 0.0f, -0.15f, 1.54f, 3.68f, 1.74f, 1.82f);
    // Pearl-white main excursion deckhouse, upper panoramic pavilion, and forward wheelhouse (mat 11).
    b.loft(11u, {0.0f, -0.22f, 1.82f, 4.92f, 0.54f}, {0.0f, -0.22f, 1.74f, 4.78f, 1.26f});
    b.loft(11u, {0.0f, -0.15f, 1.50f, 3.62f, 1.26f}, {0.0f, -0.15f, 1.44f, 3.52f, 1.74f});
    b.loft(11u, {0.0f, 0.85f, 1.06f, 1.32f, 1.82f}, {0.0f, 0.80f, 0.94f, 1.14f, 2.18f});
    // Warm incandescent saloon ribbon windows along port/starboard flanks & bow lounge (mat 15).
    for (float side : {-1.0f, 1.0f}) {
        b.box(15u, side * 0.90f, -0.22f, 0.08f, 4.30f, 0.70f, 1.10f);
        b.box(15u, side * 0.74f, -0.15f, 0.08f, 3.08f, 1.38f, 1.66f);
    }
    b.box(15u, 0.0f, 2.22f, 1.34f, 0.08f, 0.72f, 1.08f);
    // Smoked reflective wheelhouse glazing (mat 12, UVs clamped [0.15, 0.85]).
    b.box(12u, 0.0f, 1.46f, 0.86f, 0.08f, 1.90f, 2.10f);
    for (float side : {-1.0f, 1.0f}) {
        b.box(12u, side * 0.51f, 0.84f, 0.06f, 0.92f, 1.90f, 2.10f);
    }
    // Port amber nav light + masthead beacon (mat 16) and starboard emerald nav light (mat 6).
    b.box(16u, -0.92f, 1.18f, 0.14f, 0.22f, 1.74f, 1.88f);
    b.box(16u, 0.0f, 0.82f, 0.16f, 0.16f, 2.18f, 2.25f);
    b.box(6u, 0.92f, 1.18f, 0.14f, 0.22f, 1.74f, 1.88f);

    Bmesh mesh = b.finish();
    clampProceduralMaterialUvs(mesh);
    return mesh;
}

Bmesh buildShenzhenPatrolCraft() {
    // Sleek Shenzhen Bay maritime patrol cutter (+Z forward, waterline y=0, part = kHuangpuVessel).
    // Dimensions: L=5.40 (z in [-2.70, +2.70]), B=1.50, H=1.48 above waterline.
    // 7 submeshes: mat 0 (steel hull), 6 (cyan patrol stripe + stbd lamp), 11 (white cabin),
    //              12 (smoked bridge glazing), 15 (warm cabin glow), 16 (port + masthead lamp), 23 (stainless radar arch).
    ModuleBuilder b{kHuangpuVessel, {}};
    // Tapered dark steel hull + pointed bow (mat 0).
    b.loft(0u, {0.0f, -0.20f, 1.18f, 4.10f, -0.14f}, {0.0f, -0.10f, 1.50f, 4.60f, 0.44f});
    b.loft(0u, {0.0f, 2.05f, 1.06f, 0.65f, -0.14f}, {0.0f, 2.35f, 0.44f, 0.70f, 0.44f});
    // Crisp pearl-white patrol cabin & wheelhouse (mat 11).
    b.loft(11u, {0.0f, -0.15f, 1.16f, 2.55f, 0.44f}, {0.0f, -0.25f, 1.00f, 2.15f, 1.12f});
    b.box(11u, 0.0f, -0.25f, 0.96f, 1.90f, 1.12f, 1.20f);
    // Smoked reflective wheelhouse glazing (mat 12, UVs clamped [0.15, 0.85]).
    b.box(12u, 0.0f, 0.96f, 0.86f, 0.08f, 0.78f, 1.04f);
    for (float side : {-1.0f, 1.0f}) {
        b.box(12u, side * 0.54f, -0.15f, 0.06f, 1.65f, 0.78f, 1.02f);
    }
    // Warm cabin interior band & aft deck lamp (mat 15).
    for (float side : {-1.0f, 1.0f}) {
        b.box(15u, side * 0.56f, -0.15f, 0.06f, 1.45f, 0.54f, 0.72f);
    }
    b.box(15u, 0.0f, -1.42f, 0.52f, 0.08f, 0.64f, 0.84f);
    // Stainless radar arch & mast (mat 23).
    for (float side : {-1.0f, 1.0f}) {
        b.box(23u, side * 0.40f, -0.45f, 0.08f, 0.10f, 1.12f, 1.40f);
    }
    b.box(23u, 0.0f, -0.45f, 0.88f, 0.12f, 1.34f, 1.42f);
    b.box(23u, 0.0f, -0.45f, 0.42f, 0.14f, 1.42f, 1.48f);
    // Cyan patrol hull accent stripe & starboard emerald nav lantern (mat 6).
    for (float side : {-1.0f, 1.0f}) {
        b.box(6u, side * 0.75f, 0.35f, 0.06f, 2.30f, 0.28f, 0.40f);
    }
    b.box(6u, 0.72f, 0.55f, 0.16f, 0.22f, 0.92f, 1.08f);
    // Port amber nav lantern & masthead beacon (mat 16).
    b.box(16u, -0.72f, 0.55f, 0.16f, 0.22f, 0.92f, 1.08f);
    b.box(16u, 0.0f, -0.45f, 0.14f, 0.14f, 1.40f, 1.48f);

    Bmesh mesh = b.finish();
    clampProceduralMaterialUvs(mesh);
    return mesh;
}

Bmesh buildVesselWake() {
    // Low-contrast non-emissive matte Kelvin V-wake ribbon (mat 24, rasterOnly, 1 submesh).
    // Local origin z=0 is at the vessel stern; ribbons trail strictly along -Z to z=-3.60.
    // Sits +0.025..+0.055 above the water plane for zero Z-fighting.
    ModuleBuilder b{kHuangpuWake, {}};
    constexpr uint32_t kFoam = 24u;
    constexpr float yBot = 0.025f, yTop = 0.055f;
    for (float side : {-1.0f, 1.0f}) {
        // Two diverging 17-degree Kelvin arm segments (width 0.30..0.34 -> >= 9 px on screen).
        addWakeRibbonSegment(b, kFoam, side * 0.56f, 0.0f, 0.30f, side * 1.12f, -1.80f, 0.34f, yBot, yTop);
        addWakeRibbonSegment(b, kFoam, side * 1.12f, -1.80f, 0.34f, side * 1.66f, -3.60f, 0.28f, yBot, yTop);
    }
    // Subtle stern propwash center ribbon.
    addWakeRibbonSegment(b, kFoam, 0.0f, 0.0f, 0.42f, 0.0f, -2.40f, 0.30f, yBot, yTop);
    return b.finish();
}

Bmesh buildShenzhenBuoy(bool starboard) {
    // IALA Region A lateral channel buoy (China / Shenzhen Bay):
    // - Port (starboard=false): mat 9 crimson body (strict UV island) + mat 16 warm amber lantern.
    // - Starboard (starboard=true): mat 25 opaque jade-green body + mat 6 emerald lantern.
    // 4 submeshes: [0, 9/25, 23, 16/6].
    ModuleBuilder b{kShenzhenBuoy, {}};
    const uint32_t bodyMat = starboard ? 25u : 9u;
    const uint32_t lampMat = starboard ? 6u : 16u;
    // Steel float collar embedded into water (mat 0).
    b.loft(0u, {0.0f, 0.0f, 1.08f, 1.08f, -0.15f}, {0.0f, 0.0f, 0.96f, 0.96f, 0.26f});
    // Painted lateral can/pillar body (mat 9 Port crimson / mat 25 Starboard jade-green).
    b.loft(bodyMat, {0.0f, 0.0f, 0.72f, 0.72f, 0.26f}, {0.0f, 0.0f, 0.52f, 0.52f, 0.88f});
    // Brushed stainless lattice tower (mat 23).
    for (float sx : {-0.18f, 0.18f}) {
        for (float sz : {-0.18f, 0.18f}) {
            b.box(23u, sx, sz, 0.06f, 0.06f, 0.88f, 1.14f);
        }
    }
    b.box(23u, 0.0f, 0.0f, 0.42f, 0.42f, 1.10f, 1.16f);
    // Glowing top lantern crown (width 0.30 -> >= 9 px on screen).
    b.box(lampMat, 0.0f, 0.0f, 0.30f, 0.30f, 1.16f, 1.42f);

    Bmesh mesh = b.finish();
    clampProceduralMaterialUvs(mesh);
    return mesh;
}

Bmesh buildTrafficCapsule() {
    // Compact low-poly night-traffic vehicle capsule (+Z forward, road surface y=0, rasterOnly).
    // Strictly 3 submeshes: mat 0 (dark steel chassis/cabin), mat 15 (warm front headlights),
    //                       mat 16 (warm rear taillights).
    ModuleBuilder b{kTrafficCapsule, {}};
    b.box(0u, 0.0f, 0.0f, 0.56f, 1.14f, 0.03f, 0.24f);
    b.loft(0u, {0.0f, -0.04f, 0.48f, 0.72f, 0.24f}, {0.0f, -0.06f, 0.38f, 0.48f, 0.41f});
    // Front twin headlight bar (+Z) and rear taillight bar (-Z), height 0.12 (>= 4.5 px at d=45 w).
    b.box(15u, 0.0f, 0.57f, 0.46f, 0.08f, 0.10f, 0.22f);
    b.box(16u, 0.0f, -0.57f, 0.48f, 0.08f, 0.11f, 0.23f);
    return b.finish();
}

VesselPose huangpuVesselPose(float riverSeconds, float motion) noexcept {
    const float m = std::clamp(motion, 0.0f, 1.0f);
    const float dt = std::clamp(riverSeconds - 46.0f, 0.0f, 8.0f);
    VesselPose pose{};
    pose.center = {
        -11.5f,
        -1.40f + 0.022f * m * std::sin(riverSeconds * 1.4f),
        56.8f + 0.50f * dt * m};
    pose.yaw = 0.0f; // +Z heading parallel to existing Huangpu barges
    pose.pitch = 0.012f * m * std::sin(riverSeconds * 1.2f);
    pose.roll = 0.020f * m * std::cos(riverSeconds * 1.6f);
    return pose;
}

VesselPose shenzhenPatrolPose(float filmSeconds, float motion, bool exploreActive) noexcept {
    constexpr float kHalfPi = 1.57079632679f;
    const float m = std::clamp(motion, 0.0f, 1.0f);
    VesselPose pose{};
    if (exploreActive) {
        // Smooth elliptical bay patrol loop inside X in [-16.0, +11.0], Z in [22.2, 27.8] (zero 180-deg flip).
        const float a = (filmSeconds - 258.0f) * 0.055f * m;
        const float cs = std::cos(a), sn = std::sin(a);
        pose.center = {
            -2.5f + 13.5f * sn,
            -1.10f + 0.020f * m * std::sin(filmSeconds * 1.5f),
            25.0f + 2.8f * cs};
        pose.yaw = std::atan2(13.5f * cs, -2.8f * sn);
    } else {
        const float dt = std::clamp(filmSeconds - 258.0f, -13.0f, 17.0f);
        pose.center = {
            -8.5f + 0.72f * dt * m,
            -1.10f + 0.020f * m * std::sin(filmSeconds * 1.5f),
            25.0f};
        pose.yaw = kHalfPi; // +X eastward across Shenzhen Bay
    }
    pose.pitch = 0.014f * m * std::sin(filmSeconds * 1.3f);
    pose.roll = 0.024f * m * std::cos(filmSeconds * 1.7f);
    return pose;
}

BuoyPose shenzhenBuoyPose(uint32_t index, float sceneTime, float motion) noexcept {
    struct Anchor { float x, z, phase; bool starboard; };
    constexpr std::array<Anchor, kShenzhenBuoyCount> kAnchors{{
        {-17.0f, 19.5f, 0.4f, false}, // Port 0
        {-5.5f,  19.5f, 2.1f, false}, // Port 1
        {-15.0f, 30.5f, 1.3f, true},  // Starboard 0
        {-1.5f,  30.5f, 3.7f, true}   // Starboard 1
    }};
    const auto& a = kAnchors[index % kShenzhenBuoyCount];
    const float m = std::clamp(motion, 0.0f, 1.0f);
    const float t = sceneTime * m;
    BuoyPose pose{};
    pose.center = {a.x, -1.10f + 0.035f * m * std::sin(t * 1.35f + a.phase), a.z};
    pose.pitch = 0.042f * m * std::sin(t * 1.15f + a.phase * 1.3f);
    pose.roll = 0.045f * m * std::cos(t * 1.25f + a.phase * 0.9f);
    pose.starboard = a.starboard;
    return pose;
}

TrafficPose shenzhenTrafficPose(uint32_t index, float sceneTime, float motion) noexcept {
    constexpr float kPi = 3.14159265359f;
    constexpr float kHalfPi = 1.57079632679f;
    const float m = std::clamp(motion, 0.0f, 1.0f);
    const uint32_t idx = index % kShenzhenTrafficCapsuleCount;
    // Deterministic per-capsule phase jitter so vehicle spacing reads organically.
    const float jitter = float(mixBits(idx * 2654435761u + 0x517cc1b7u) & 0xFFFFu) / 65535.0f;
    TrafficPose pose{};

    if (idx < 10u) {
        // East Cable-Stayed Waterfront Bridge (part 0 mat 1, isAvenue() == false):
        // Lane 0 (idx 0..4): Northbound X=23.15, Z in [-4.5, +38.8]
        // Lane 1 (idx 5..9): Southbound X=21.85, Z in [-4.5, +38.8]
        const bool southbound = idx >= 5u;
        const uint32_t slot = southbound ? (idx - 5u) : idx;
        constexpr float zMin = -4.5f, zMax = 38.8f;
        constexpr float span = zMax - zMin; // 43.3 w
        const float base = (float(slot) + 0.25f + 0.45f * jitter) * (span / 5.0f);
        const float speed = southbound ? -3.8f : 4.2f;
        const float u = base + speed * (sceneTime - 245.0f) * m;
        const float wrapF = std::floor(u / span);
        const float s = u - wrapF * span;
        pose.center = {southbound ? 21.85f : 23.15f, 1.87f, zMin + s};
        pose.yaw = southbound ? kPi : 0.0f;
        pose.scale = smoothstep01(0.0f, 0.8f, s) * smoothstep01(0.0f, 0.8f, span - s);
        pose.wrapIndex = static_cast<int32_t>(wrapF);
    } else {
        // Houhai Seawall Waterfront Boulevard (part 0 mat 2, Z=37.75, Y=0.30, X in [-25.1, +62.0]):
        // West endpoint X=-25.1 sits behind the concrete ramp column; East X=+62.0 is off-screen.
        const uint32_t slot = idx - 10u; // 0..11 (12 vehicles)
        constexpr float xMin = -25.1f, xMax = 62.0f;
        constexpr float span = xMax - xMin; // 87.1 w
        const float base = (float(slot) + 0.20f + 0.50f * jitter) * (span / 12.0f);
        const float u = base + 3.6f * (sceneTime - 245.0f) * m;
        const float wrapF = std::floor(u / span);
        const float s = u - wrapF * span;
        pose.center = {xMin + s, 0.30f, 37.75f};
        pose.yaw = kHalfPi;
        pose.scale = smoothstep01(0.0f, 0.8f, s) * smoothstep01(0.0f, 0.8f, span - s);
        pose.wrapIndex = static_cast<int32_t>(wrapF);
    }
    return pose;
}

Bmesh buildAirspacePod() {
    // Distant autonomous quad-tiltrotor eVTOL commuter pod (+Z forward, rasterOnly = true).
    // Dimensions: wingspan W=2.60w (x in [-1.30, +1.30]), L=1.80w (z in [-0.90, +0.90]), H=0.65w.
    // Strictly 4 submeshes (untouched m2_mesh.hlsl materials):
    //   mat 11 (pearl-white fuselage/wings/shrouds), mat 15 (warm opal cabin/headlight),
    //   mat 16 (warm-amber port nav pod), mat 6 (emerald-cyan starboard nav pod).
    ModuleBuilder b{kAirspacePod, {}};
    // Tapered aerodynamic fuselage hull (mat 11).
    b.loft(11u, {0.0f, 0.0f, 0.72f, 1.48f, -0.22f}, {0.0f, 0.04f, 0.88f, 1.72f, 0.08f});
    b.loft(11u, {0.0f, 0.04f, 0.88f, 1.72f, 0.08f}, {0.0f, -0.06f, 0.56f, 1.18f, 0.34f});
    // Swept tandem front/rear wings and twin vertical tail fins (mat 11).
    b.box(11u, 0.0f,  0.34f, 2.34f, 0.28f, -0.02f, 0.08f);
    b.box(11u, 0.0f, -0.44f, 2.18f, 0.26f,  0.02f, 0.12f);
    for (float side : {-1.0f, 1.0f}) {
        b.loft(11u, {side * 0.42f, -0.68f, 0.08f, 0.36f, 0.08f},
                    {side * 0.52f, -0.78f, 0.06f, 0.22f, 0.43f});
        // Fore and aft ducted lift-fan nacelles at wingtips (mat 11).
        b.tank(11u, side * 1.14f,  0.34f, 0.32f, 0.38f, -0.08f, 0.14f);
        b.tank(11u, side * 1.06f, -0.44f, 0.30f, 0.36f, -0.04f, 0.18f);
    }
    // Warm opal cabin glazing band & nose lamp (mat 15).
    b.box(15u, 0.0f,  0.76f, 0.54f, 0.16f, 0.04f, 0.20f);
    for (float side : {-1.0f, 1.0f}) {
        b.box(15u, side * 0.42f, 0.12f, 0.08f, 0.86f, 0.08f, 0.22f);
    }
    // Port warm-amber (-X, mat 16) and starboard emerald-cyan (+X, mat 6) wingtip navigation pods.
    b.box(16u, -1.24f,  0.34f, 0.12f, 0.26f, 0.00f, 0.14f);
    b.box(16u, -1.16f, -0.44f, 0.10f, 0.22f, 0.04f, 0.16f);
    b.box(6u,   1.24f,  0.34f, 0.12f, 0.26f, 0.00f, 0.14f);
    b.box(6u,   1.16f, -0.44f, 0.10f, 0.22f, 0.04f, 0.16f);
    return b.finish();
}

Bmesh buildRooftopStrobe() {
    // Synchronized warm-amber rooftop aviation warning beacon (world units, pedestal base y=0, rasterOnly = true).
    // Strictly 2 submeshes (untouched m2_mesh.hlsl materials):
    //   Submesh 0 (mat 9, strict UV island [0.02,0.07]x[0.80,0.92]): crimson pedestal & guard collar (steady scale 1.0).
    //   Submesh 1 (mat 16, warm amber emissive): faceted lantern crown (y in [0.38, 0.84], base 0.46x0.46 w),
    //             scaled smoothly around yPivot=0.38 w by rooftopStrobeCrownScale() for zero-shader-edit 0.5 Hz pulse.
    ModuleBuilder b{kRooftopStrobe, {}};
    // Crimson steel housing pedestal embedded 0.04 w into roof parapet + upper collar (mat 9).
    b.loft(9u, {0.0f, 0.0f, 0.42f, 0.42f, -0.04f}, {0.0f, 0.0f, 0.28f, 0.28f, 0.34f});
    b.box(9u, 0.0f, 0.0f, 0.38f, 0.38f, 0.32f, 0.38f);
    // Warm-amber octagonal beacon lantern crown (mat 16, width 0.46 w -> >= 4-6 px even at DLSS Quality trough).
    b.tank(16u, 0.0f, 0.0f, 0.46f, 0.46f, 0.38f, 0.74f);
    b.loft(16u, {0.0f, 0.0f, 0.40f, 0.40f, 0.74f}, {0.0f, 0.0f, 0.22f, 0.22f, 0.84f});

    Bmesh mesh = b.finish();
    clampProceduralMaterialUvs(mesh);
    return mesh;
}

AirspacePose shanghaiCorridorJetPose(float riverSeconds, float motion) noexcept {
    constexpr float kHalfPi = 1.57079632679f;
    const float m = std::clamp(motion, 0.0f, 1.0f);
    AirspacePose pose{};
    pose.center = {56.0f + 4.2f * (riverSeconds - 50.0f) * m, 92.0f, 155.0f};
    pose.yaw = kHalfPi; // Eastbound (+X) along high PVG/SHA departure corridor
    pose.scale = 0.65f;
    return pose;
}

AirspacePose taipeiSongshanJetPose(float filmSeconds, float motion) noexcept {
    constexpr float kHalfPi = 1.57079632679f;
    const float m = std::clamp(motion, 0.0f, 1.0f);
    AirspacePose pose{};
    pose.center = {108.0f - 3.6f * (filmSeconds - 318.0f) * m, 68.0f, -125.0f};
    pose.yaw = -kHalfPi; // Westbound (-X) high Songshan approach across twilight sky
    pose.scale = 0.72f;
    return pose;
}

AirspacePose shenzhenAirspacePodPose(uint32_t index, float filmSeconds, float motion) noexcept {
    constexpr float kHalfPi = 1.57079632679f;
    const float m = std::clamp(motion, 0.0f, 1.0f);
    const float dt = std::clamp(filmSeconds - 258.0f, -13.0f, 17.0f);
    AirspacePose pose{};
    if ((index % kShenzhenAirspacePodCount) == 0u) {
        pose.center = {
            -18.0f + 1.8f * dt * m,
            28.0f + 0.12f * m * std::sin(filmSeconds * 0.9f),
            105.0f};
        pose.yaw = kHalfPi;
    } else {
        pose.center = {
            32.0f - 1.7f * dt * m,
            36.0f + 0.14f * m * std::cos(filmSeconds * 0.8f),
            130.0f};
        pose.yaw = -kHalfPi;
    }
    pose.scale = 1.0f;
    return pose;
}

float rooftopStrobeCrownScale(float sceneTime, bool reducedFlash, float motion) noexcept {
    if (reducedFlash) return 0.65f;
    const float m = std::clamp(motion, 0.0f, 1.0f);
    if (m < 0.01f) return 0.85f;
    const float wrapped = std::fmod(std::fmod(sceneTime, 2.0f) + 2.0f, 2.0f);
    const float dist = std::min(wrapped, 2.0f - wrapped); // Peaks at even seconds (86s, 258s, 318s)
    constexpr float kSigma = 0.11f; // ~260 ms FWHM smooth Gaussian pulse (0.5 Hz = 30 fpm)
    const float pulse = std::exp(-0.5f * (dist / kSigma) * (dist / kSigma));
    return 0.65f + (1.22f - 0.65f) * pulse;
}

namespace {
struct WorldTri {
    Point a{}, b{}, c{};
    float areaW = 0.0f;
    float maxY = -1e20f;
};

bool pointInTriXZ(float px, float pz, const Point& a, const Point& b, const Point& c) noexcept {
    const float v0x = c[0] - a[0], v0z = c[2] - a[2];
    const float v1x = b[0] - a[0], v1z = b[2] - a[2];
    const float v2x = px - a[0],   v2z = pz - a[2];
    const float dot00 = v0x * v0x + v0z * v0z;
    const float dot01 = v0x * v1x + v0z * v1z;
    const float dot02 = v0x * v2x + v0z * v2z;
    const float dot11 = v1x * v1x + v1z * v1z;
    const float dot12 = v1x * v2x + v1z * v2z;
    const float denom = dot00 * dot11 - dot01 * dot01;
    if (std::abs(denom) < 1e-10f) return false;
    const float inv = 1.0f / denom;
    const float u = (dot11 * dot02 - dot01 * dot12) * inv;
    const float v = (dot00 * dot12 - dot01 * dot02) * inv;
    return u >= -1e-4f && v >= -1e-4f && (u + v) <= 1.0f + 1e-4f;
}

// Tests whether triangle (a, b, c) rises above (wy + 0.15) anywhere over the horizontal circle
// centered at (wx, wz) with radius r (exact local height: vertices in circle, closest edge point
// with vertical-edge NaN guard, and exact plane height at center + steepest-gradient rim point).
bool triangleObstructsFootprint(const WorldTri& tri, float wx, float wy, float wz, float r) noexcept {
    const float yThresh = wy + 0.15f;
    if (tri.maxY <= yThresh) return false;
    const float r2 = r * r;
    const Point pts[3]{tri.a, tri.b, tri.c};

    // 1. Any triangle vertex inside horizontal circle above yThresh.
    for (const auto& p : pts) {
        const float dx = p[0] - wx, dz = p[2] - wz;
        if (dx * dx + dz * dz <= r2 && p[1] > yThresh) return true;
    }

    // 2. Closest point on each triangle edge in XZ (guards vertical edges against 0/0 NaN).
    for (int e = 0; e < 3; ++e) {
        const Point& p0 = pts[e];
        const Point& p1 = pts[(e + 1) % 3];
        const float ex = p1[0] - p0[0], ez = p1[2] - p0[2];
        const float len2 = ex * ex + ez * ez;
        if (len2 < 1e-8f) {
            const float dx = p0[0] - wx, dz = p0[2] - wz;
            if (dx * dx + dz * dz <= r2 && std::max(p0[1], p1[1]) > yThresh) return true;
        } else {
            const float t = std::clamp(((wx - p0[0]) * ex + (wz - p0[2]) * ez) / len2, 0.0f, 1.0f);
            const float cx = p0[0] + t * ex, cz = p0[2] + t * ez;
            const float dx = cx - wx, dz = cz - wz;
            if (dx * dx + dz * dz <= r2) {
                const float cy = p0[1] + t * (p1[1] - p0[1]);
                if (cy > yThresh) return true;
            }
        }
    }

    // 3. Exact plane height at center and steepest-ascent rim point along plane gradient.
    const Point n = cross(subtract(tri.b, tri.a), subtract(tri.c, tri.a));
    if (std::abs(n[1]) > 1e-4f) {
        const float gx = -n[0] / n[1];
        const float gz = -n[2] / n[1];
        auto planeY = [&](float x, float z) noexcept -> float {
            return tri.a[1] + gx * (x - tri.a[0]) + gz * (z - tri.a[2]);
        };
        if (pointInTriXZ(wx, wz, tri.a, tri.b, tri.c) && planeY(wx, wz) > yThresh) return true;
        const float gLen = std::hypot(gx, gz);
        if (gLen > 1e-6f) {
            const float rx = wx + r * (gx / gLen);
            const float rz = wz + r * (gz / gLen);
            if (pointInTriXZ(rx, rz, tri.a, tri.b, tri.c) && planeY(rx, rz) > yThresh) return true;
        }
        // Also test the 4 cardinal rim points in case the steepest gradient point lies outside the triangle.
        const float offsets[4][2]{{r, 0.0f}, {-r, 0.0f}, {0.0f, r}, {0.0f, -r}};
        for (const auto& off : offsets) {
            const float sx = wx + off[0], sz = wz + off[1];
            if (pointInTriXZ(sx, sz, tri.a, tri.b, tri.c) && planeY(sx, sz) > yThresh) return true;
        }
    }
    return false;
}

bool plateauSupportsPedestal(const std::vector<WorldTri>& plateau, float wx, float wz) noexcept {
    constexpr float kHalf = 0.22f; // Pedestal base half-width is 0.21 w (0.42 w full width)
    const float samples[5][2]{
        {wx, wz},
        {wx - kHalf, wz - kHalf}, {wx + kHalf, wz - kHalf},
        {wx + kHalf, wz + kHalf}, {wx - kHalf, wz + kHalf}
    };
    for (const auto& s : samples) {
        bool covered = false;
        for (const auto& tri : plateau) {
            if (pointInTriXZ(s[0], s[1], tri.a, tri.b, tri.c)) {
                covered = true;
                break;
            }
        }
        if (!covered) return false;
    }
    return true;
}

bool findSupportedPlateauAnchor(const std::vector<WorldTri>& plateau, float& outX, float& outY, float& outZ) noexcept {
    if (plateau.empty()) return false;
    double sumX = 0.0, sumY = 0.0, sumZ = 0.0, sumA = 0.0;
    for (const auto& tri : plateau) {
        const double cx = (double(tri.a[0]) + tri.b[0] + tri.c[0]) / 3.0;
        const double cy = (double(tri.a[1]) + tri.b[1] + tri.c[1]) / 3.0;
        const double cz = (double(tri.a[2]) + tri.b[2] + tri.c[2]) / 3.0;
        sumX += cx * tri.areaW;
        sumY += cy * tri.areaW;
        sumZ += cz * tri.areaW;
        sumA += tri.areaW;
    }
    if (sumA > 1e-6) {
        const float cx = float(sumX / sumA), cy = float(sumY / sumA), cz = float(sumZ / sumA);
        if (plateauSupportsPedestal(plateau, cx, cz)) {
            outX = cx; outY = cy; outZ = cz;
            return true;
        }
    }
    std::vector<size_t> order(plateau.size());
    std::iota(order.begin(), order.end(), 0u);
    std::sort(order.begin(), order.end(), [&](size_t lhs, size_t rhs) {
        return plateau[lhs].areaW > plateau[rhs].areaW;
    });
    for (size_t idx : order) {
        const auto& tri = plateau[idx];
        const float cx = (tri.a[0] + tri.b[0] + tri.c[0]) / 3.0f;
        const float cy = (tri.a[1] + tri.b[1] + tri.c[1]) / 3.0f;
        const float cz = (tri.a[2] + tri.b[2] + tri.c[2]) / 3.0f;
        if (plateauSupportsPedestal(plateau, cx, cz)) {
            outX = cx; outY = cy; outZ = cz;
            return true;
        }
    }
    return false;
}
} // namespace

std::vector<RooftopStrobeAnchor> buildCityRooftopStrobeAnchors(
    uint32_t kit,
    const Bmesh& postAppendAuthored,
    const CityModuleLayout& layout)
{
    std::vector<RooftopStrobeAnchor> out;
    if (kit > 2u || postAppendAuthored.proceduralFallback || postAppendAuthored.vertices.empty()) return out;

    const float kitScale = (kit == 2u) ? 0.08f : 1.0f;
    const float ox = (kit == 2u) ? 18.5f : 0.0f;
    const float oz = (kit == 2u) ? 60.0f : 0.0f;
    auto kitToWorld = [&](const float* p) noexcept -> Point {
        return {ox + p[0] * kitScale, p[1] * kitScale, oz + p[2] * kitScale};
    };
    auto inCityEnvelope = [&](float wx, float wy, float wz) noexcept -> bool {
        if (kit == 0u) return wz >= 68.0f && wz <= 108.0f && std::abs(wx) <= 45.0f && wy >= 24.0f && wy <= 42.0f;
        if (kit == 1u) return wz >= 52.0f && wz <= 145.0f && std::abs(wx) <= 78.0f && wy >= 20.0f && wy <= 48.0f;
        const float d101 = std::hypot(wx - 18.5f, wz - 60.0f);
        const float dSanctuary = std::hypot(wx, wz);
        return d101 >= 14.0f && d101 <= 85.0f && dSanctuary >= 18.0f && wy >= 10.0f && wy <= 36.0f;
    };

    // Spatial hash of ALL triangles in postAppendAuthored (4 w XZ cells) for exact local-height overhead checks.
    constexpr float kCell = 4.0f;
    struct GridKey {
        int32_t gx = 0, gz = 0;
        bool operator==(const GridKey&) const noexcept = default;
    };
    struct GridKeyHash {
        size_t operator()(const GridKey& k) const noexcept {
            return size_t(mixBits(uint32_t(k.gx) * 73856093u ^ uint32_t(k.gz) * 19349663u));
        }
    };
    std::vector<WorldTri> authoredTris;
    authoredTris.reserve(postAppendAuthored.indices.size() / 3u);
    std::unordered_map<GridKey, std::vector<uint32_t>, GridKeyHash> authoredGrid;
    for (const auto& sub : postAppendAuthored.submeshes) {
        for (uint32_t t = 0u; t + 2u < sub.indexCount; t += 3u) {
            const Point a = kitToWorld(postAppendAuthored.vertices[postAppendAuthored.indices[sub.firstIndex + t]].positionMaterial);
            const Point b = kitToWorld(postAppendAuthored.vertices[postAppendAuthored.indices[sub.firstIndex + t + 1u]].positionMaterial);
            const Point c = kitToWorld(postAppendAuthored.vertices[postAppendAuthored.indices[sub.firstIndex + t + 2u]].positionMaterial);
            const float maxY = std::max({a[1], b[1], c[1]});
            const float minX = std::min({a[0], b[0], c[0]}), maxX = std::max({a[0], b[0], c[0]});
            const float minZ = std::min({a[2], b[2], c[2]}), maxZ = std::max({a[2], b[2], c[2]});
            // Skip triangles completely outside the padded envelope region to keep startup fast.
            if (kit == 0u && (maxZ < 60.0f || minZ > 116.0f || maxX < -53.0f || minX > 53.0f)) continue;
            if (kit == 1u && (maxZ < 44.0f || minZ > 153.0f || maxX < -86.0f || minX > 86.0f)) continue;
            if (kit == 2u && (maxZ < -35.0f || minZ > 155.0f || maxX < -75.0f || minX > 115.0f)) continue;
            const uint32_t triIdx = static_cast<uint32_t>(authoredTris.size());
            authoredTris.push_back({a, b, c, 0.0f, maxY});
            const int32_t gx0 = int32_t(std::floor(minX / kCell)), gx1 = int32_t(std::floor(maxX / kCell));
            const int32_t gz0 = int32_t(std::floor(minZ / kCell)), gz1 = int32_t(std::floor(maxZ / kCell));
            for (int32_t gz = gz0; gz <= gz1; ++gz)
                for (int32_t gx = gx0; gx <= gx1; ++gx)
                    authoredGrid[{gx, gz}].push_back(triIdx);
        }
    }

    auto hasAuthoredAbove = [&](float wx, float wy, float wz) noexcept -> bool {
        constexpr float kRad = 0.35f;
        const int32_t gx0 = int32_t(std::floor((wx - kRad) / kCell));
        const int32_t gx1 = int32_t(std::floor((wx + kRad) / kCell));
        const int32_t gz0 = int32_t(std::floor((wz - kRad) / kCell));
        const int32_t gz1 = int32_t(std::floor((wz + kRad) / kCell));
        for (int32_t gz = gz0; gz <= gz1; ++gz) {
            for (int32_t gx = gx0; gx <= gx1; ++gx) {
                const auto it = authoredGrid.find({gx, gz});
                if (it == authoredGrid.end()) continue;
                for (uint32_t ti : it->second) {
                    if (triangleObstructsFootprint(authoredTris[ti], wx, wy, wz, kRad)) return true;
                }
            }
        }
        return false;
    };

    // World AABBs for ALL non-furniture/non-grove placements in this city (empty for Shanghai kit 0).
    struct PlacementAabb {
        size_t placementIdx = 0u;
        float minX = 0.0f, maxX = 0.0f, minY = 0.0f, maxY = 0.0f, minZ = 0.0f, maxZ = 0.0f;
    };
    std::vector<PlacementAabb> placementAabbs;
    auto transformPlacementPoint = [&](const CityModulePlacement& p, const float* local) noexcept -> Point {
        const float kx = p.rows[0] * local[0] + p.rows[1] * local[1] + p.rows[2] * local[2] + p.rows[3];
        const float ky = p.rows[4] * local[0] + p.rows[5] * local[1] + p.rows[6] * local[2] + p.rows[7];
        const float kz = p.rows[8] * local[0] + p.rows[9] * local[1] + p.rows[10] * local[2] + p.rows[11];
        return {ox + kx * kitScale, ky * kitScale, oz + kz * kitScale};
    };
    if (kit == 1u || kit == 2u) {
        for (size_t pi = 0u; pi < layout.placements.size(); ++pi) {
            const auto& p = layout.placements[pi];
            if (p.kit != kit || p.part == kFurniturePart || p.part == kGrovePart) continue;
            if (p.modules[0] >= layout.modules.size()) continue;
            const auto& b = layout.modules[p.modules[0]].bounds;
            PlacementAabb box{pi, 1e20f, -1e20f, 1e20f, -1e20f, 1e20f, -1e20f};
            for (unsigned c = 0u; c < 8u; ++c) {
                const float lp[3]{(c & 1u) ? b[3] : b[0], (c & 2u) ? b[4] : b[1], (c & 4u) ? b[5] : b[2]};
                const Point wp = transformPlacementPoint(p, lp);
                box.minX = std::min(box.minX, wp[0]); box.maxX = std::max(box.maxX, wp[0]);
                box.minY = std::min(box.minY, wp[1]); box.maxY = std::max(box.maxY, wp[1]);
                box.minZ = std::min(box.minZ, wp[2]); box.maxZ = std::max(box.maxZ, wp[2]);
            }
            placementAabbs.push_back(box);
        }
    }
    auto hasPlacementAbove = [&](float wx, float wy, float wz, size_t skipPlacementIdx) noexcept -> bool {
        constexpr float kRad = 0.35f;
        for (const auto& box : placementAabbs) {
            if (box.placementIdx == skipPlacementIdx) continue;
            if (wx >= box.minX - kRad && wx <= box.maxX + kRad &&
                wz >= box.minZ - kRad && wz <= box.maxZ + kRad &&
                box.maxY > wy + 0.15f) {
                return true;
            }
        }
        return false;
    };

    struct Candidate {
        float wx = 0.0f, wy = 0.0f, wz = 0.0f;
    };
    std::vector<Candidate> candidates;

    // Source A (all kits 0, 1, 2): Unobstructed surviving authored connected shells.
    const float minAuthoredArea = (kit == 2u) ? 2.0f : 4.0f;
    for (const auto& sub : postAppendAuthored.submeshes) {
        const bool eligiblePart = (kit == 0u)
            ? (sub.part == 3u || sub.part == 4u)
            : (sub.part == 2u || sub.part == 3u || sub.part == 4u);
        if (!eligiblePart || sub.material == 6u || sub.material == 15u || sub.material == 16u) continue;
        for (const auto& shell : connectedShells(postAppendAuthored, sub)) {
            std::vector<WorldTri> upTris;
            float maxUpY = -1e20f;
            for (uint32_t f : shell.faces) {
                const uint32_t base = sub.firstIndex + 3u * f;
                const Point a = kitToWorld(postAppendAuthored.vertices[postAppendAuthored.indices[base]].positionMaterial);
                const Point b = kitToWorld(postAppendAuthored.vertices[postAppendAuthored.indices[base + 1u]].positionMaterial);
                const Point c = kitToWorld(postAppendAuthored.vertices[postAppendAuthored.indices[base + 2u]].positionMaterial);
                const Point n = cross(subtract(b, a), subtract(c, a));
                const float len = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
                if (len > 1e-6f && (n[1] / len) >= 0.95f) {
                    const float triMaxY = std::max({a[1], b[1], c[1]});
                    maxUpY = std::max(maxUpY, triMaxY);
                    upTris.push_back({a, b, c, 0.5f * len, triMaxY});
                }
            }
            if (upTris.empty()) continue;
            std::vector<WorldTri> plateau;
            float plateauArea = 0.0f;
            for (const auto& tri : upTris) {
                if (std::min({tri.a[1], tri.b[1], tri.c[1]}) >= maxUpY - 0.02f) {
                    plateau.push_back(tri);
                    plateauArea += tri.areaW;
                }
            }
            if (plateauArea < minAuthoredArea) continue;
            float ax = 0.0f, ay = 0.0f, az = 0.0f;
            if (!findSupportedPlateauAnchor(plateau, ax, ay, az)) continue;
            if (!inCityEnvelope(ax, ay, az)) continue;
            if (hasAuthoredAbove(ax, ay, az)) continue;
            if (hasPlacementAbove(ax, ay, az, SIZE_MAX)) continue;
            candidates.push_back({ax, ay, az});
        }
    }

    // Source B (kits 1 & 2 ONLY): Permanent LOD-2 real flat top triangles of layout.placements
    // (mounts beacons on the actual flat top of hero crowns / rooftop structures, verified clear of LOD-0 details).
    if (kit == 1u || kit == 2u) {
        for (const auto& box : placementAabbs) {
            const auto& p = layout.placements[box.placementIdx];
            if (p.modules[2] >= layout.modules.size() || p.modules[0] >= layout.modules.size()) continue;
            // Quick envelope reject using placement world AABB.
            if (kit == 1u && (box.maxZ < 52.0f || box.minZ > 145.0f || box.maxX < -78.0f || box.minX > 78.0f || box.maxY < 20.0f)) continue;
            if (kit == 2u && (box.maxY < 10.0f || box.minY > 36.0f)) continue;

            const Bmesh& lod2 = layout.modules[p.modules[2]];
            std::vector<WorldTri> upTris;
            float maxUpY = -1e20f;
            for (const auto& sub : lod2.submeshes) {
                if ((sub.part >> 16) != 0u || sub.material == 10u) continue;
                for (uint32_t t = 0u; t + 2u < sub.indexCount; t += 3u) {
                    const Point a = transformPlacementPoint(p, lod2.vertices[lod2.indices[sub.firstIndex + t]].positionMaterial);
                    const Point b = transformPlacementPoint(p, lod2.vertices[lod2.indices[sub.firstIndex + t + 1u]].positionMaterial);
                    const Point c = transformPlacementPoint(p, lod2.vertices[lod2.indices[sub.firstIndex + t + 2u]].positionMaterial);
                    const Point n = cross(subtract(b, a), subtract(c, a));
                    const float len = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
                    if (len > 1e-6f && (n[1] / len) >= 0.95f) {
                        const float triMaxY = std::max({a[1], b[1], c[1]});
                        maxUpY = std::max(maxUpY, triMaxY);
                        upTris.push_back({a, b, c, 0.5f * len, triMaxY});
                    }
                }
            }
            if (upTris.empty()) continue;
            std::vector<WorldTri> plateau;
            float plateauArea = 0.0f;
            for (const auto& tri : upTris) {
                if (std::min({tri.a[1], tri.b[1], tri.c[1]}) >= maxUpY - 0.02f) {
                    plateau.push_back(tri);
                    plateauArea += tri.areaW;
                }
            }
            if (plateauArea < 0.50f) continue;
            float ax = 0.0f, ay = 0.0f, az = 0.0f;
            if (!findSupportedPlateauAnchor(plateau, ax, ay, az)) continue;
            if (!inCityEnvelope(ax, ay, az)) continue;
            if (hasAuthoredAbove(ax, ay, az)) continue;
            if (hasPlacementAbove(ax, ay, az, box.placementIdx)) continue;

            // Verify no LOD-0 detail/mast inside this same placement rises above the beacon footprint.
            const Bmesh& lod0 = layout.modules[p.modules[0]];
            bool selfLod0Obstructed = false;
            for (const auto& sub : lod0.submeshes) {
                for (uint32_t t = 0u; t + 2u < sub.indexCount; t += 3u) {
                    const Point a = transformPlacementPoint(p, lod0.vertices[lod0.indices[sub.firstIndex + t]].positionMaterial);
                    const Point b = transformPlacementPoint(p, lod0.vertices[lod0.indices[sub.firstIndex + t + 1u]].positionMaterial);
                    const Point c = transformPlacementPoint(p, lod0.vertices[lod0.indices[sub.firstIndex + t + 2u]].positionMaterial);
                    const float triMaxY = std::max({a[1], b[1], c[1]});
                    if (triMaxY <= ay + 0.15f) continue;
                    const WorldTri wt{a, b, c, 0.0f, triMaxY};
                    if (triangleObstructsFootprint(wt, ax, ay, az, 0.35f)) {
                        selfLod0Obstructed = true;
                        break;
                    }
                }
                if (selfLod0Obstructed) break;
            }
            if (selfLod0Obstructed) continue;
            candidates.push_back({ax, ay, az});
        }
    }

    // Deterministic sort: tallest first, quantized XZ tie-break.
    std::sort(candidates.begin(), candidates.end(), [](const Candidate& lhs, const Candidate& rhs) {
        if (lhs.wy != rhs.wy) return lhs.wy > rhs.wy;
        const long lx = std::lround(lhs.wx * 100.0f), rx = std::lround(rhs.wx * 100.0f);
        if (lx != rx) return lx < rx;
        return std::lround(lhs.wz * 100.0f) < std::lround(rhs.wz * 100.0f);
    });

    std::vector<Candidate> chosen;
    auto canAccept = [&](const Candidate& c) noexcept -> bool {
        for (const auto& o : chosen) {
            if (std::hypot(c.wx - o.wx, c.wz - o.wz) < 12.0f) return false;
        }
        return true;
    };
    if (kit == 2u) {
        // Balanced 360-deg Taipei crown orbit diversity: up to 3 south (wz < 60), up to 3 north (wz >= 60), then backfill.
        uint32_t southCount = 0u, northCount = 0u;
        for (const auto& c : candidates) {
            if (c.wz < 60.0f && southCount < 3u && canAccept(c)) {
                chosen.push_back(c);
                ++southCount;
            } else if (c.wz >= 60.0f && northCount < 3u && canAccept(c)) {
                chosen.push_back(c);
                ++northCount;
            }
            if (chosen.size() >= kMaxRooftopStrobesPerCity) break;
        }
        for (const auto& c : candidates) {
            if (chosen.size() >= kMaxRooftopStrobesPerCity) break;
            if (canAccept(c)) chosen.push_back(c);
        }
    } else {
        for (const auto& c : candidates) {
            if (chosen.size() >= kMaxRooftopStrobesPerCity) break;
            if (canAccept(c)) chosen.push_back(c);
        }
    }

    out.reserve(chosen.size());
    for (const auto& c : chosen) {
        RooftopStrobeAnchor anchor{};
        anchor.kitPos = {(c.wx - ox) / kitScale, c.wy / kitScale, (c.wz - oz) / kitScale};
        anchor.kit = kit;
        anchor.seed = mixBits(kit * 7919u ^ mixBits(uint32_t(std::lround(c.wx * 16.0f))) ^
                              mixBits(uint32_t(std::lround(c.wz * 16.0f)) + 313u));
        out.push_back(anchor);
    }
    return out;
}
} // namespace boo
