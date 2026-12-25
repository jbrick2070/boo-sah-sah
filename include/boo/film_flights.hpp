#pragma once

// The full film's long camera flights (docs/film_shot_list.md). Each one is a single smooth curve through
// a few authored keys: position, pan, tilt and lens all keep a continuous speed and acceleration, so the
// camera glides through its keys instead of stopping at them. Everything is a pure function of film time,
// so a flight is identical every run and seeks exactly.
//
//   Witness      0:48-1:22  a night heron, seen only in a mirror; turn, and it is leaving; back out past the stelae
//   One take     1:30-3:44  from behind a mirror into the flower, the water, the weave, the iris, the courier, the storm
//   With kites   3:46-4:05  off the particle crown and into the flock
//   Homecoming   4:35-4:55  up the dark wall and over its edge to the flower, then up to the stars
//   Crown        5:01-5:19  round Taipei 101 and in to its lit heart
//   Pull-back    5:19-5:38.5  one long move away from the tower, down to the orchid, in on its bloom
//   Keepsake     5:38.5-5:43.4  back again: a flower in a bathroom vase
//
// Each one hides something and then shows it (docs/film_shot_list.md has the reason for every move).
// Key times sit on the soundtrack's bars and beats, so retime them against the table in that document.
//
// The sanctuary changes its set at 1:40, 2:30 and 3:15. At each change the flight is close against the
// orchid's lip, so the glass fills the frame while the scenery behind it is exchanged.
//
// The flights run at full motion only. Reduced Motion keeps the film's gentle cameras (src/render/m1_scene.cpp).
// Header-only, so the unit tests can call it.

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>

namespace boo {

// Film world metres: Y up, +X east, +Z north. `look` is any point along the view.
struct FlightKey { double t; std::array<double, 3> eye, look; double fov; };
struct FlightPose { std::array<double, 3> eye, look; double fov, bank; };
// A pose the flight joins at one end, with its speed there (metres and radians per second).
struct FlightJoin { FlightKey key; std::array<double, 3> eyeSpeed{}; double panSpeed = 0.0, tiltSpeed = 0.0, fovSpeed = 0.0; };

inline constexpr std::size_t kFlightMaxKeys = 40;

// The film moments at which the sanctuary's set changes behind the orchid's glass, and the point on the
// lip the camera closes in on.
inline constexpr std::array<double, 3> kGlassDoorways{100.0, 150.0, 195.0};
inline constexpr std::array<float, 3> kGlassDoorwayFocus{0.04f, 5.74f, 5.02f};

// At this moment the terrace becomes the bathroom and the flower a keepsake 1/26 of its size. The camera moves
// with it, so the flower does not change on screen.
inline constexpr double kKeepsakeDoorway = 338.5;
// The city's light starts passing into the orchid (keepsakeLightEnabled() in m2_mesh.hlsl).
inline constexpr double kKeepsakeLightStart = 333.0;
// Windows and Mac ask this one question. Benchmarks keep the picture their published scores were made with.
constexpr bool keepsakeLightOn(bool fullFilm, bool orbital, double filmTime, bool switchedOff, bool benchmark) {
    return fullFilm && !orbital && filmTime >= kKeepsakeLightStart && !switchedOff && !benchmark;
}

inline constexpr double kWitnessStart = 48.0, kWitnessEnd = 82.0;
inline constexpr double kOneTakeStart = 90.0, kOneTakeEnd = 224.4;
inline constexpr double kKiteFlightStart = 226.0, kKiteFlightEnd = 245.0;
inline constexpr double kHomecomingStart = 275.0, kHomecomingEnd = 295.0;
inline constexpr double kCrownStart = 301.0, kPullBackStart = 318.67, kPullBackEnd = kKeepsakeDoorway;
inline constexpr double kKeepsakeEnd = 343.4;

// Interior keys. The first and last keys of the one take, the first of the kite flight and the last of the
// settle are the film's own camera at that moment, joined at its own speed.
inline constexpr std::array kWitnessKeys = std::to_array<FlightKey>({
    { 51.98, { 1.25, 5.35,  3.10}, { 0.75, 5.85, 5.50}, 0.92}, // in close along the glass
    { 55.55, { 2.35, 5.50,  4.55}, { 3.00, 6.50, 7.60}, 0.78}, // past the petal's edge, to a mirror
    { 57.78, { 2.55, 5.95,  6.20}, { 3.86, 7.05, 7.57}, 0.62},
    { 60.46, { 2.46, 6.35,  7.40}, { 3.84, 7.22, 7.52}, 0.36}, // the heron crosses the dark glass
    { 62.69, { 2.32, 6.62,  7.66}, { 3.84, 7.14, 7.52}, 0.30},
    { 65.36, { 2.15, 6.52,  7.70}, { 4.05, 7.55, 4.10}, 0.54}, // turn: it was behind us
    { 68.04, { 1.85, 6.35,  7.70}, {-1.00, 7.78, -0.76}, 0.31}, // and it is leaving
    { 71.60, { 0.75, 6.00,  8.35}, {-0.30, 6.30, 2.00}, 0.70},
    { 75.18, { 0.15, 5.65,  9.90}, { 0.00, 5.80, 5.50}, 0.66}, // back out between two mirrors
    { 78.74, { 0.95, 5.45, 11.60}, { 0.05, 5.70, 5.50}, 0.58},
    { 82.0, { 2.95, 5.30, 12.30}, { 0.35, 5.60, 5.80}, 0.52}, // and out of sight behind one
});
inline constexpr std::array kOneTakeKeys = std::to_array<FlightKey>({
    { 90.0, {-4.30, 5.00,  0.10}, {-0.30, 5.60, 5.40}, 0.70}, // from behind the edge of a mirror
    { 93.5, {-3.20, 5.15,  0.20}, {-0.10, 5.65, 5.40}, 0.70},
    { 96.55, {-1.45, 5.45,  1.55}, { 0.00, 5.70, 5.40}, 0.66},
    {100.0, {-0.10, 5.72,  3.95}, { 0.04, 5.76, 5.30}, 0.50}, // through the glass: mirrors to velvet
    {103.40, { 0.75, 5.00,  2.70}, { 0.05, 5.40, 5.50}, 0.68},
    {107.23, { 1.00, 3.75,  1.75}, { 0.30, 3.35, 4.90}, 0.80}, // down the stem, and leave the flower above
    {110.79, { 0.70, 3.14,  1.55}, { 0.10, 3.10, 5.50}, 0.72}, // along the lit water
    {114.35, { 0.10, 3.12,  2.55}, {-0.10, 3.60, 5.60}, 0.80},
    {117.91, {-0.95, 3.25,  3.75}, { 0.00, 5.70, 5.35}, 1.00}, // beneath it: it towers over us
    {123.24, {-2.10, 3.75,  3.05}, {-1.20, 5.80, 4.90}, 0.92},
    {126.79, {-2.40, 4.40,  2.30}, {-2.20, 6.20, 4.20}, 0.84}, // up under the weave
    {130.35, {-2.35, 5.20,  2.00}, {-1.90, 6.80, 4.10}, 0.80},
    {135.68, {-1.55, 7.20,  1.60}, {-0.80, 7.75, 4.10}, 0.74},
    {139.24, {-0.75, 9.10,  1.10}, {-0.20, 7.80, 4.20}, 0.76},
    {142.80, {-0.05, 9.95,  1.10}, { 0.00, 6.50, 5.30}, 0.80}, // over the crown of the arch: the flower on its lit pool
    {146.36, { 0.55, 8.00,  1.90}, { 0.05, 6.00, 5.40}, 0.74},
    {150.0, { 0.12, 5.76,  3.95}, { 0.04, 5.76, 5.30}, 0.50}, // through the glass: velvet to Madame N
    {153.5, {-0.70, 5.60,  2.20}, { 0.00, 5.80, 5.50}, 0.70},
    {157.0, { 0.60, 5.50,  0.20}, { 0.00, 5.70, 5.60}, 0.84}, // the iris opens around the flower
    {160.0, { 2.30, 5.35,  1.60}, { 0.40, 5.50, 6.00}, 0.82},
    {163.2, { 2.70, 5.30,  4.40}, { 3.30, 5.80, 9.00}, 0.82}, // past the petal's edge towards the courier
    {166.2, { 1.90, 5.40,  7.00}, { 4.40, 6.10, 9.60}, 0.84},
    {168.8, { 0.60, 5.50,  9.60}, { 3.50, 5.90, 8.90}, 0.84},
    {172.0, { 1.30, 5.45, 12.40}, { 3.30, 5.00, 8.70}, 0.78}, // the case comes down against the orchid
    {175.0, { 2.40, 5.15, 13.00}, { 3.35, 4.60, 8.53}, 0.72},
    {178.0, { 2.30, 5.15, 13.30}, { 3.00, 4.70, 8.50}, 0.74},
    {182.0, {-1.50, 6.00, 13.60}, { 0.30, 5.20, 6.00}, 0.78}, // around the sanctuary behind its columns
    {186.0, {-6.60, 6.60, 10.40}, {-0.20, 5.30, 5.60}, 0.80},
    {189.0, {-7.70, 6.30,  5.20}, { 0.00, 5.40, 5.50}, 0.78},
    {192.0, {-4.70, 6.00,  0.20}, { 0.00, 5.60, 5.40}, 0.72},
    {195.0, {-0.10, 5.74,  3.95}, { 0.04, 5.76, 5.30}, 0.50}, // through the glass: ecology to particles
    {198.80, {-1.40, 5.60,  2.30}, { 0.00, 5.80, 5.50}, 0.84}, // among the strands as they close into a ring
    {203.23, {-2.45, 5.40,  2.75}, { 0.10, 5.70, 5.50}, 0.98},
    {206.78, {-0.80, 5.75,  1.85}, { 0.10, 5.70, 5.50}, 1.04}, // carried round with them
    {210.33, { 1.55, 5.35,  2.15}, { 0.05, 5.80, 5.50}, 1.08},
    {213.89, { 2.25, 4.55,  3.05}, { 0.05, 6.20, 5.50}, 1.10},
    {216.90, { 1.95, 5.70,  3.45}, { 0.00, 6.00, 5.50}, 1.10},
    {220.0, { 1.75, 10.60, 3.00}, { 0.00, 5.70, 5.50}, 1.12}, // and rise out through the ring they make
    {222.4, { 2.60, 14.40, 2.10}, { 0.00, 5.60, 5.50}, 1.14},
});
inline constexpr std::array kKiteFlightKeys = std::to_array<FlightKey>({
    {230.0, {  8.60, 15.60, 13.50}, { 10.00, 10.50, 45.00}, 0.96},
    {234.0, { 13.20, 11.40, 33.00}, {  6.50, 10.80, 46.50}, 0.80},
    {237.0, {  8.20,  9.90, 39.80}, {  0.00, 10.00, 38.20}, 0.74}, // in among them, into the afterglow
    {240.0, { -0.30, 10.10, 36.60}, { -7.50, 10.80, 32.60}, 0.74},
    {243.0, { -7.20, 11.70, 33.60}, {-14.50, 13.10, 30.70}, 0.76},
    {245.0, {-11.00, 13.30, 32.70}, {-17.60, 15.10, 31.80}, 0.78},
});
inline constexpr std::array kHomecomingKeys = std::to_array<FlightKey>({
    {275.0, {16.60, 1.45,  6.90}, { 7.60, 3.60, 4.70}, 0.76}, // low in the gardens, the wall against the last light
    {278.0, {12.40, 1.65,  5.20}, { 6.00, 4.00, 4.50}, 0.80},
    {280.66, { 9.80, 2.70,  3.40}, { 3.40, 4.90, 4.70}, 0.82},
    {282.47, { 7.90, 4.20,  1.50}, { 0.90, 5.60, 5.20}, 0.82}, // over its edge
    {286.09, { 3.70, 5.25, -1.80}, { 0.00, 5.80, 5.55}, 0.80},
    {289.71, { 0.60, 5.35, -1.10}, { 0.00, 5.75, 5.60}, 0.80},
    {291.53, { 1.10, 6.60, -1.60}, { 0.50, 7.80, 6.50}, 0.84},
    {295.0, { 3.40, 12.60, -4.80}, { 6.80, 25.00, 10.00}, 0.90},
});
// Taipei 101: heading round the axis (0 is the terrace side, towards +X), distance, height, aim height and lens.
struct CrownKey { double t, heading, radius, height, aim, fov; };
inline constexpr std::array kCrownFlightKeys = std::to_array<CrownKey>({
    {301.0, 1.75, 29.0, 40.5, 35.0, 0.82},
    {306.0, 2.90, 24.0, 38.0, 33.6, 0.78},
    {311.43, 4.25, 15.0, 34.6, 32.9, 0.68},
    {315.05, 5.45, 9.60, 33.3, 32.6, 0.58},
    {318.67, 5.95, 9.40, 33.2, 32.6, 0.58},
});
inline constexpr std::array kPullBackKeys = std::to_array<FlightKey>({
    {322.30, {14.10, 33.00, 46.50}, {18.50, 32.40, 60.00}, 0.66},
    {325.0, {10.60, 30.40, 36.20}, {18.50, 30.00, 60.00}, 0.76},
    {328.0, { 6.60, 24.00, 23.20}, {17.00, 25.00, 60.00}, 0.84},
    {330.5, { 3.90, 16.80, 11.40}, {13.00, 18.00, 45.00}, 0.88},
    {332.5, { 1.90, 10.90,  2.60}, { 7.00, 11.00, 28.00}, 0.88},
    {334.0, { 0.70,  7.40, -0.70}, { 1.80,  7.20, 12.00}, 0.84},
});
// The keepsake: offsets from the flower's centre at its full size, scaled with it at the doorway.
inline constexpr std::array<double, 3> kTerraceFlower{0.0, 5.85, 5.5}, kKeepsakeFlower{0.402, 3.737, 6.235};
inline constexpr double kKeepsakeScale = 0.038, kKeepsakeTurn = -0.08; // of the full-size flower; radians about Y
// 0 on the terrace, 1 in the bathroom: the set, the flower and the city all change together.
inline constexpr float keepsakeCare(double filmTime) noexcept { return filmTime >= kKeepsakeDoorway ? 1.0f : 0.0f; }
struct KeepsakeKey { double t; std::array<double, 3> offset; double fov; };
inline constexpr std::array kKeepsakeKeys = std::to_array<KeepsakeKey>({
    {335.7, {-0.10, -0.55, -6.20}, 0.71},
    {337.22, {-0.60, -0.10, -5.65}, 0.46},
    {338.5, {-0.90,  0.10, -5.40}, 0.30},
    {339.7, {-1.20,  0.35, -5.50}, 0.28},
});
inline constexpr std::array kKeepsakeRoomKeys = std::to_array<FlightKey>({
    {340.39, { 0.30, 3.78, 5.86}, { 0.39, 3.74, 6.23}, 0.34},
    {341.6, { 0.07, 3.82, 5.36}, { 0.32, 3.74, 6.24}, 0.45},
    {342.6, {-0.34, 3.86, 4.74}, { 0.08, 3.80, 6.30}, 0.55},
});

namespace film_flight_detail {
struct Sample { double value, acceleration; };

// The cubic spline through (t[i], y[i]) with the given end speeds: continuous speed and acceleration.
inline Sample spline(const double* t, const double* y, std::size_t n, double speed0, double speed1, double x) noexcept {
    std::array<double, kFlightMaxKeys> speed{}, upper{};
    speed[0] = speed0;
    speed[n - 1] = speed1;
    for (std::size_t i = 1; i + 1 < n; ++i) {
        const double before = t[i] - t[i - 1], after = t[i + 1] - t[i];
        const double right = 3.0 * ((y[i] - y[i - 1]) * after / before + (y[i + 1] - y[i]) * before / after);
        // The first row has no upper[0], so its known end speed moves to the right-hand side by itself.
        const double pivot = 2.0 * (before + after) - after * upper[i - 1];
        upper[i] = before / pivot;
        speed[i] = (right - after * speed[i - 1]) / pivot;
    }
    for (std::size_t i = n - 1; i-- > 1;) speed[i] -= upper[i] * speed[i + 1];
    std::size_t k = 0;
    while (k + 2 < n && x >= t[k + 1]) ++k;
    const double h = t[k + 1] - t[k], u = std::clamp((x - t[k]) / h, 0.0, 1.0);
    const double a = y[k], b = y[k + 1], va = speed[k] * h, vb = speed[k + 1] * h;
    const double c2 = 3.0 * (b - a) - 2.0 * va - vb, c3 = 2.0 * (a - b) + va + vb;
    return {a + u * (va + u * (c2 + u * c3)), (2.0 * c2 + 6.0 * c3 * u) / (h * h)};
}

inline double wrapNear(double angle, double reference) noexcept {
    return reference + std::remainder(angle - reference, 6.283185307179586);
}
inline double panOf(const FlightKey& k) noexcept { return std::atan2(k.look[0] - k.eye[0], k.look[2] - k.eye[2]); }
inline double tiltOf(const FlightKey& k) noexcept {
    return std::atan2(k.look[1] - k.eye[1], std::hypot(k.look[0] - k.eye[0], k.look[2] - k.eye[2]));
}
inline double rangeOf(const FlightKey& k) noexcept {
    return std::max(0.05, std::hypot(k.look[0] - k.eye[0], k.look[1] - k.eye[1], k.look[2] - k.eye[2]));
}

// Flies start -> keys -> end. Pan and tilt are interpolated as angles, as an operator turns a head.
inline FlightPose fly(const FlightJoin* start, const FlightKey* keys, std::size_t count, const FlightJoin* end, double t) noexcept {
    std::array<double, kFlightMaxKeys> time{};
    std::array<std::array<double, kFlightMaxKeys>, 7> channel{};
    std::size_t n = 0;
    const auto add = [&](const FlightKey& k) {
        time[n] = k.t;
        for (std::size_t axis = 0; axis < 3; ++axis) channel[axis][n] = k.eye[axis];
        channel[3][n] = n ? wrapNear(panOf(k), channel[3][n - 1]) : panOf(k);
        channel[4][n] = tiltOf(k);
        channel[5][n] = std::log(rangeOf(k));
        channel[6][n] = k.fov;
        ++n;
    };
    if (start) add(start->key);
    for (std::size_t i = 0; i < count; ++i) add(keys[i]);
    if (end) add(end->key);
    // An end without a join is an edit: the flight is already under way, at its average speed there.
    const auto endSpeed = [&](std::size_t c, const FlightJoin* join, bool first) {
        if (!join) return first ? (channel[c][1] - channel[c][0]) / (time[1] - time[0])
                                : (channel[c][n - 1] - channel[c][n - 2]) / (time[n - 1] - time[n - 2]);
        return c < 3 ? join->eyeSpeed[c] : c == 3 ? join->panSpeed : c == 4 ? join->tiltSpeed : c == 6 ? join->fovSpeed : 0.0;
    };
    std::array<Sample, 7> at{};
    for (std::size_t c = 0; c < 7; ++c)
        at[c] = spline(time.data(), channel[c].data(), n, endSpeed(c, start, true), endSpeed(c, end, false), t);
    const double pan = at[3].value, tilt = at[4].value, range = std::exp(at[5].value);
    FlightPose pose{};
    pose.eye = {at[0].value, at[1].value, at[2].value};
    pose.look = {pose.eye[0] + range * std::cos(tilt) * std::sin(pan), pose.eye[1] + range * std::sin(tilt),
                 pose.eye[2] + range * std::cos(tilt) * std::cos(pan)};
    pose.fov = at[6].value;
    // The lean of a coordinated turn: positive towards the camera's right.
    const double right = at[0].acceleration * std::cos(pan) - at[2].acceleration * std::sin(pan);
    pose.bank = std::atan2(right, 9.81);
    return pose;
}
} // namespace film_flight_detail

inline CrownKey crownFlight(double t) noexcept {
    std::array<double, kCrownFlightKeys.size()> time{};
    std::array<std::array<double, kCrownFlightKeys.size()>, 5> channel{};
    constexpr std::size_t n = kCrownFlightKeys.size();
    for (std::size_t i = 0; i < n; ++i) {
        const CrownKey& k = kCrownFlightKeys[i];
        time[i] = k.t;
        channel[0][i] = k.heading; channel[1][i] = k.radius; channel[2][i] = k.height; channel[3][i] = k.aim; channel[4][i] = k.fov;
    }
    std::array<double, 5> value{};
    for (std::size_t c = 0; c < value.size(); ++c)
        value[c] = film_flight_detail::spline(time.data(), channel[c].data(), n,
            (channel[c][1] - channel[c][0]) / (time[1] - time[0]), 0.0, t).value; // comes to rest at the lantern
    return {t, value[0], value[1], value[2], value[3], value[4]};
}

} // namespace boo
