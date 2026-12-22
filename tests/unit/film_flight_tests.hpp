#pragma once
// The film's aerial flights: what they may change, how they move, and what they must not hit.
#include "boo/bmesh.hpp"
#include "boo/city_modules.hpp"
#include "boo/film_flights.hpp"
#include "boo/m1_scene.hpp"
#include "boo/settings.hpp"

#include <array>
#include <cmath>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace boo::film_flight_tests {
using Vec = std::array<float, 3>;
inline Vec sub(Vec a, Vec b) { return {a[0] - b[0], a[1] - b[1], a[2] - b[2]}; }
inline float dot(Vec a, Vec b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
inline float length(Vec a) { return std::sqrt(dot(a, a)); }

inline M1CameraState film(double t, float motion = 1.0f, int rate = 48000, bool reducedFlash = false) {
    return evaluateShowCamera(ShowVisualMode::FullFilm360s, std::llround(t * rate), rate, 0.5f, reducedFlash, motion);
}
inline Vec eye(const M1CameraState& c) { return {c.eye[0], c.eye[1], c.eye[2]}; }
inline Vec aim(const M1CameraState& c) {
    const Vec d{c.target[0] - c.eye[0], c.target[1] - c.eye[1], c.target[2] - c.eye[2]};
    const float n = length(d);
    return {d[0] / n, d[1] / n, d[2] / n};
}

struct Window { double start, end; };
inline constexpr Window kFlights[] = {{48.0, 82.0}, {90.0, 224.4}, {226.0, 245.0}, {275.0, 295.0}, {301.0, 319.0}, {319.0, kKeepsakeDoorway},
                                    {kKeepsakeDoorway, 343.4}};

// Distance from a point to a triangle (Ericson, Real-Time Collision Detection 5.1.5).
inline float distanceToTriangle(Vec p, Vec a, Vec b, Vec c) {
    const auto at = [&](Vec o, Vec e, float s) { return length(sub(p, {o[0] + e[0] * s, o[1] + e[1] * s, o[2] + e[2] * s})); };
    const Vec ab = sub(b, a), ac = sub(c, a), ap = sub(p, a);
    const float d1 = dot(ab, ap), d2 = dot(ac, ap);
    if (d1 <= 0.f && d2 <= 0.f) return length(ap);
    const Vec bp = sub(p, b);
    const float d3 = dot(ab, bp), d4 = dot(ac, bp);
    if (d3 >= 0.f && d4 <= d3) return length(bp);
    const float vc = d1 * d4 - d3 * d2;
    if (vc <= 0.f && d1 >= 0.f && d3 <= 0.f) return at(a, ab, d1 / (d1 - d3));
    const Vec cp = sub(p, c);
    const float d5 = dot(ab, cp), d6 = dot(ac, cp);
    if (d6 >= 0.f && d5 <= d6) return length(cp);
    const float vb = d5 * d2 - d1 * d6;
    if (vb <= 0.f && d2 >= 0.f && d6 <= 0.f) return at(a, ac, d2 / (d2 - d6));
    const float va = d3 * d6 - d5 * d4;
    if (va <= 0.f && d4 - d3 >= 0.f && d5 - d6 >= 0.f) return at(b, sub(c, b), (d4 - d3) / ((d4 - d3) + (d5 - d6)));
    const float sum = va + vb + vc;
    if (std::abs(sum) < 1e-20f) return length(ap);
    const float v = vb / sum, w = vc / sum;
    return length(sub(ap, {ab[0] * v + ac[0] * w, ab[1] * v + ac[1] * w, ab[2] * v + ac[2] * w}));
}
} // namespace boo::film_flight_tests

// Benchmark protocol 4 renders fixed film moments: a camera change there would need a new protocol.
bool testBenchmarkMomentsKeepTheirCamera() {
    using namespace boo;
    struct Moment { double t; std::array<float, 3> eye, target; float fov; };
    for (const Moment& m : {Moment{3.5, {3.6f, 3.15f, 5.0f}, {-7.4f, 3.6f, 1.2f}, 0.95f},
                            Moment{47.0, {-0.35481f, 5.80001f, 2.52105f}, {0.f, 5.55f, 5.5f}, 1.18f},
                            Moment{86.0, {-0.3889f, 5.8f, 2.52531f}, {0.f, 5.55f, 5.5f}, 1.18f},
                            Moment{225.0, {3.37994f, 16.55f, 1.4f}, {0.f, 5.55f, 5.5f}, 1.14f},
                            Moment{298.0, {1.53853f, 5.62566f, -0.43151f}, {-0.25539f, 5.75f, 5.65f}, 0.8f},
                            Moment{343.5, {-0.57415f, 3.88532f, 4.35605f}, {-0.06585f, 3.84585f, 6.38452f}, 0.58213f}}) {
        const auto c = film_flight_tests::film(m.t);
        for (int axis = 0; axis < 3; ++axis)
            BOO_CHECK(std::abs(c.eye[axis] - m.eye[axis]) < 2e-5f && std::abs(c.target[axis] - m.target[axis]) < 2e-5f);
        BOO_CHECK(std::abs(c.fovYRadians - m.fov) < 2e-5f);
        for (const auto& flight : film_flight_tests::kFlights) BOO_CHECK(m.t < flight.start || m.t >= flight.end);
    }
    return true;
}

bool testFilmFlightsAreSmooth() {
    using namespace boo;
    using namespace film_flight_tests;
    constexpr double step = 1.0 / 30.0;
    for (const auto& flight : kFlights) {
        auto before = film(flight.start);
        for (double t = flight.start + step; t < flight.end - 1e-6; t += step) {
            const auto now = film(t);
            BOO_CHECK(now.insert == before.insert); // one move, no inserts
            BOO_CHECK(length(sub(eye(now), eye(before))) / step < 7.5);
            BOO_CHECK(std::acos(std::min(1.f, dot(aim(now), aim(before)))) / step < 0.61); // 35 degrees a second
            BOO_CHECK(std::abs(now.fovYRadians - before.fovYRadians) / step < 0.2);
            const Vec up{now.up[0], now.up[1], now.up[2]};
            BOO_CHECK(std::abs(length(up) - 1.f) < 1e-4f && up[1] > 0.96f); // a lean, never a roll
            // Seeking lands on the same frame, whatever the soundtrack's sample rate.
            const auto seek = film(std::llround(t * 100.0) / 100.0, 1.f, 44100), same = film(std::llround(t * 100.0) / 100.0);
            for (int axis = 0; axis < 3; ++axis) BOO_CHECK(seek.eye[axis] == same.eye[axis] && seek.up[axis] == same.up[axis]);
            before = now;
        }
    }
    // Taken up from the film camera and handed back to it without a jump.
    for (const double join : {48.0, 224.4, 226.0, 319.0, 343.4}) {
        const auto a = film(join - 1.0 / 240.0), b = film(join + 1.0 / 240.0);
        BOO_CHECK(length(sub(eye(a), eye(b))) < 0.05f && dot(aim(a), aim(b)) > 0.9998f);
        BOO_CHECK(std::abs(a.fovYRadians - b.fovYRadians) < 0.01f);
    }
    // The set changes while the flower's lip fills the frame.
    for (const double doorway : kGlassDoorways) {
        const auto c = film(doorway);
        const Vec toLip{float(kGlassDoorwayFocus[0]) - c.eye[0], float(kGlassDoorwayFocus[1]) - c.eye[1],
                        float(kGlassDoorwayFocus[2]) - c.eye[2]};
        BOO_CHECK(length(toLip) < 1.2f && dot(toLip, aim(c)) / length(toLip) > 0.97f && c.fovYRadians < 0.55f);
    }
    // Terrace to bathroom: the flower keeps its size and place on screen while everything behind it changes.
    const auto framed = [](double t) {
        const auto c = film(t);
        const auto& at = keepsakeCare(t) > 0.f ? kKeepsakeFlower : kTerraceFlower;
        const double size = keepsakeCare(t) > 0.f ? kKeepsakeScale : 1.0;
        const Vec to{float(at[0]) - c.eye[0], float(at[1]) - c.eye[1], float(at[2]) - c.eye[2]};
        return std::pair{double(length(to)) / size, double(dot(to, aim(c)) / length(to))};
    };
    const auto terrace = framed(kKeepsakeDoorway - 1.0 / 240.0), room = framed(kKeepsakeDoorway + 1.0 / 240.0);
    BOO_CHECK(std::abs(terrace.first / room.first - 1.0) < 0.01 && terrace.second > 0.999 && room.second > 0.999);
    BOO_CHECK(std::abs(film(kKeepsakeDoorway - 1.0 / 240.0).fovYRadians - film(kKeepsakeDoorway + 1.0 / 240.0).fovYRadians) < 0.01f);
    // Round Taipei 101 one way only, always on its axis, closing in on the lit deck.
    double sweep = 0.0;
    for (double t = kCrownStart; t < kPullBackStart - step; t += step) {
        const Vec axis{18.5f, 0.f, 60.f}, a = sub(eye(film(t)), axis), b = sub(eye(film(t + step)), axis);
        const double turn = std::remainder(std::atan2(b[0], -b[2]) - std::atan2(a[0], -a[2]), 6.283185307179586);
        BOO_CHECK(turn > -1e-5 && std::hypot(b[0], b[2]) > 9.0 && std::hypot(b[0], b[2]) < 30.0);
        const auto c = film(t);
        BOO_CHECK(std::hypot(c.target[0] - axis[0], c.target[2] - axis[2]) < 0.1 * std::hypot(a[0], a[2]));
        sweep += turn;
    }
    BOO_CHECK(sweep > 3.8);
    // Reduced Motion never flies: the camera stays level and slow.
    for (const auto& flight : kFlights) {
        for (double t = flight.start; t < flight.end; t += 0.5) {
            const auto c = film(t, 0.35f);
            BOO_CHECK(c.up[0] == 0.f && c.up[1] == 1.f && c.up[2] == 0.f);
        }
    }
    // Reduced Flash slows the birds and the courier. The camera must still find the first and miss the second.
    for (const bool reducedFlash : {false, true}) {
        const float motion = cityFlightMotion(reducedFlash, 1.f);
        for (double t = 235.0; t < 240.5; t += 0.5) {
            const auto c = film(t, 1.f, 48000, reducedFlash);
            const Vec bird = sub(birdFlightPose(2, 0, float(t), motion, false).center, eye(c));
            BOO_CHECK(dot(bird, aim(c)) / length(bird) > std::cos(0.5f * c.fovYRadians));
        }
        for (double t = 150.0; t < 207.0; t += 0.05)
            BOO_CHECK(length(sub(sanctuaryCourierPosition(float(t), motion), eye(film(t, 1.f, 48000, reducedFlash)))) > 1.2f);
    }
    return true;
}

// Rooms behind windows stand on the wall's bitangent, so it must point up there. Everywhere else it follows
// the normal maps, whose green channel points towards falling v.
bool testCityBitangentsKeepRoomsUpright() {
    using namespace boo;
    uint32_t walls = 0, others = 0;
    for (const auto& [kit, name] : {std::pair{1u, "shenzhen_evtol"}, std::pair{2u, "taipei_101_hero"}}) {
        Bmesh mesh;
        BOO_CHECK(loadBmesh(resolveResourcePath(std::string("assets/meshes/") + name + ".bmesh"), mesh));
        CityModuleLayout layout;
        appendCityModules(layout, kit, mesh);
        for (const Bmesh& module : layout.modules) {
            for (const BmeshVertex& v : module.vertices) {
                const float part = v.normalPart[3];
                if (part >= 60.f && part <= 62.f) {
                    BOO_CHECK(v.tangentSign[3] == 1.f);
                    // cross(normal, tangent) * sign, as roomCoordinates() builds it
                    const float up = v.normalPart[2] * v.tangentSign[0] - v.normalPart[0] * v.tangentSign[2];
                    if (std::abs(v.normalPart[1]) < 0.1f && std::abs(v.tangentSign[1]) < 0.1f) {
                        BOO_CHECK(up > 0.f);
                        ++walls;
                    }
                } else {
                    BOO_CHECK(v.tangentSign[3] == -1.f);
                    ++others;
                }
            }
        }
    }
    BOO_CHECK(walls > 1000 && others > 1000);
    return true;
}

// Every shipped triangle of the sanctuary, the flower and Taipei against the whole flight path.
bool testFilmFlightsClearTheSet() {
    using namespace boo;
    using namespace film_flight_tests;
    constexpr float cell = 4.f, reach = 0.4f, roomReach = 0.12f; // the bathroom flower is a hand's width
    struct Sample { double t; Vec eye; };
    std::map<std::pair<int, int>, std::vector<Sample>> path;
    for (const auto& flight : kFlights) {
        for (double t = flight.start; t < flight.end; t += 0.1) {
            const Vec e = eye(film(t));
            path[{int(std::floor(e[0] / cell)), int(std::floor(e[2] / cell))}].push_back({t, e});
        }
    }
    const int minX = path.begin()->first.first, maxX = path.rbegin()->first.first;
    const auto shown = [](uint32_t mesh, uint32_t part, double t) { // isPartActiveInShow() in the renderer
        if (mesh == 5u || t >= kKeepsakeDoorway) return mesh == 5u && t >= kKeepsakeDoorway;
        const bool all = t >= 275.0;
        if (mesh == 1u && part >= 200u && part <= 207u) return t < 100.0 || all;
        if (mesh == 1u && part >= 216u && part <= 219u) return (t >= 100.0 && t < 150.0) || all;
        if (mesh == 2u && part >= 220u && part <= 227u) return (t >= 150.0 && t < 195.0) || all;
        return !(mesh == 2u && part >= 230u);
    };
    bool clear = true;
    const auto test = [&](const Bmesh& mesh, const float* rows, uint32_t id) {
        for (const auto& piece : mesh.submeshes) {
            for (uint32_t j = 0; j + 2 < piece.indexCount; j += 3) {
                Vec p[3], low{1e9f, 1e9f, 1e9f}, high{-1e9f, -1e9f, -1e9f};
                for (int k = 0; k < 3; ++k) {
                    const float* v = mesh.vertices[mesh.indices[piece.firstIndex + j + k]].positionMaterial;
                    for (int a = 0; a < 3; ++a) {
                        p[k][a] = rows[a * 4] * v[0] + rows[a * 4 + 1] * v[1] + rows[a * 4 + 2] * v[2] + rows[a * 4 + 3];
                        low[a] = std::min(low[a], p[k][a] - reach);
                        high[a] = std::max(high[a], p[k][a] + reach);
                    }
                }
                const int x0 = std::max(minX, int(std::floor(low[0] / cell))), x1 = std::min(maxX, int(std::floor(high[0] / cell)));
                const int z0 = int(std::floor(low[2] / cell)), z1 = int(std::floor(high[2] / cell));
                for (int x = x0; x <= x1; ++x) {
                    for (auto it = path.lower_bound({x, z0}); it != path.end() && it->first <= std::pair{x, z1}; ++it) {
                        for (const Sample& s : it->second) {
                            if (s.eye[0] < low[0] || s.eye[0] > high[0] || s.eye[1] < low[1] || s.eye[1] > high[1] ||
                                s.eye[2] < low[2] || s.eye[2] > high[2] || !shown(id, piece.part, s.t)) continue;
                            const float gap = distanceToTriangle(s.eye, p[0], p[1], p[2]);
                            if (gap < (id == 5u ? roomReach : reach) && clear) {
                                std::cerr << "Flight at " << s.t << " s passes " << gap << " m from mesh " << id << " part " << piece.part << '\n';
                                clear = false;
                            }
                        }
                    }
                }
            }
        }
    };
    const auto load = [](const char* name, Bmesh& out) {
        return loadBmesh(resolveResourcePath(std::string("assets/meshes/") + name + ".bmesh"), out);
    };
    constexpr float still[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
    constexpr float kit[12] = {.08f, 0, 0, 18.5f, 0, .08f, 0, 0, 0, 0, .08f, 60.f};
    constexpr float iris[12] = {1, 0, 0, 0, 0, 1, 0, 5.75f, 0, 0, 1, 5.5f};
    Bmesh mesh;
    BOO_CHECK(load("glass_orchid_hero", mesh));
    float orchid[12];
    const float orchidAt[3] = {0.f, 5.85f, 5.5f};
    writeModelTransform(orchid, orchidAt, -0.10f, 0.f, 0.f, 1.05f);
    test(mesh, orchid, 0u);
    BOO_CHECK(load("enamel_cathedral", mesh));
    test(mesh, still, 1u);
    BOO_CHECK(load("microbial_sanctuary", mesh));
    Bmesh ring = mesh;
    std::erase_if(ring.submeshes, [](const auto& s) { return s.part < 220u || s.part > 223u; });
    std::erase_if(mesh.submeshes, [](const auto& s) { return s.part >= 220u && s.part <= 223u; });
    test(ring, iris, 2u);
    test(mesh, still, 2u);
    BOO_CHECK(load("dawn_alcove", mesh));
    test(mesh, still, 5u);
    BOO_CHECK(load("taipei_101_hero", mesh));
    CityModuleLayout layout;
    appendCityModules(layout, 2u, mesh);
    test(mesh, kit, 3u);
    for (const auto& placed : layout.placements) {
        float rows[12];
        for (int i = 0; i < 12; ++i) rows[i] = 0.08f * placed.rows[i] + ((i & 3) == 3 ? kit[i] : 0.f);
        test(layout.modules[placed.modules[0]], rows, 4u);
    }
    BOO_CHECK(clear);
    return true;
}
