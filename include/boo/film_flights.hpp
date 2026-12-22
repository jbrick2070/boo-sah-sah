#pragma once

// The full film's long camera flights (docs/film_shot_list.md). Each one is a single smooth curve through
// a few authored keys: position, pan, tilt and lens all keep a continuous speed and acceleration, so the
// camera glides through its keys instead of stopping at them. Everything is a pure function of film time,
// so a flight is identical every run and seeks exactly.
//
//   One take     1:30-3:27  orbit exit, pool, ribbon, iris, courier, sanctuary, particles
//   With kites   3:46-4:05  off the particle crown and into the flock
//   Homecoming   4:35-4:55  in from the east against the afterglow, round to the flower, then up to the stars
//   Crown        5:01-5:31  the turn around Taipei 101 descends from orbit, closes in, then backs away
//   Settle       5:31-5:35.5  back over the canopy and down to the orchid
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

inline constexpr double kOneTakeStart = 90.0, kOneTakeEnd = 207.0;
inline constexpr double kKiteFlightStart = 226.0, kKiteFlightEnd = 245.0;
inline constexpr double kHomecomingStart = 275.0, kHomecomingEnd = 295.0;
inline constexpr double kSettleStart = 331.0, kSettleEnd = 335.5;

// Interior keys. The first and last keys of the one take, the first of the kite flight and the last of the
// settle are the film's own camera at that moment, joined at its own speed.
inline constexpr std::array kOneTakeKeys = std::to_array<FlightKey>({
    { 93.5, {-1.70, 5.35,  0.30}, { 0.00, 5.60, 5.50}, 0.92},
    { 96.8, {-1.25, 5.45,  1.60}, { 0.00, 5.70, 5.40}, 0.74},
    {100.0, {-0.10, 5.72,  3.95}, { 0.04, 5.76, 5.30}, 0.50}, // through the glass: mirrors to velvet
    {103.0, { 0.75, 5.00,  2.70}, { 0.05, 5.40, 5.50}, 0.68},
    {107.0, { 0.60, 3.55,  0.60}, { 0.00, 5.00, 5.60}, 0.86}, // down the stem to the water
    {112.0, {-1.60, 3.20, -0.20}, { 0.10, 5.20, 5.90}, 0.92},
    {118.0, {-3.30, 3.90, -0.40}, {-0.60, 5.90, 5.00}, 0.90},
    {125.0, {-4.20, 5.10,  0.50}, {-2.50, 6.10, 4.20}, 0.78}, // up the woven ribbon
    {130.0, {-3.70, 5.95,  0.90}, {-2.10, 6.35, 4.00}, 0.74},
    {135.0, {-3.10, 6.95,  0.70}, {-1.35, 6.95, 4.00}, 0.74},
    {139.5, {-2.00, 8.40,  0.70}, {-0.55, 7.25, 4.30}, 0.76},
    {143.0, {-0.40, 9.60,  0.90}, { 0.00, 7.20, 5.20}, 0.80}, // over the crown of the arch
    {146.5, { 0.55, 8.00,  1.90}, { 0.05, 6.00, 5.40}, 0.74},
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
    {198.5, {-1.50, 5.85,  1.20}, { 0.00, 5.80, 5.50}, 0.82},
    {202.5, {-1.90, 6.00, -2.20}, { 0.00, 5.90, 5.50}, 1.04},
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
    {275.0, {26.00, 8.60, -5.00}, { 0.00, 6.80, 6.00}, 0.66},
    {279.0, {16.80, 7.20, -6.20}, { 0.00, 6.40, 5.80}, 0.72}, // the glass against the last light
    {283.0, { 8.20, 6.10, -5.60}, { 0.00, 6.00, 5.60}, 0.78},
    {286.0, { 2.90, 5.55, -3.00}, { 0.00, 5.85, 5.55}, 0.80},
    {289.0, { 0.40, 5.40, -0.60}, { 0.00, 5.75, 5.60}, 0.80},
    {291.5, { 1.00, 6.20, -1.20}, { 0.20, 7.00, 6.50}, 0.84},
    {295.0, { 3.60, 13.50, -5.50}, { 7.00, 26.00, 10.00}, 0.90},
});
inline constexpr std::array kSettleKeys = std::to_array<FlightKey>({
    {331.0, {2.60, 12.60,  4.20}, { 8.00, 15.00, 30.00}, 0.92},
    {333.0, {1.40,  9.60, -0.60}, { 3.00,  8.50, 20.00}, 0.88},
});
// Taipei 101: distance from the axis, height, aim height and lens. The turn itself is in m1_scene.cpp.
struct CrownKey { double t, radius, height, aim, fov; };
inline constexpr std::array kCrownFlightKeys = std::to_array<CrownKey>({
    {301.0, 29.6, 43.0, 36.0, 0.84},
    {306.0, 25.0, 38.5, 33.6, 0.80},
    {312.5, 16.5, 34.0, 32.7, 0.66},
    {318.5, 22.0, 40.2, 34.6, 0.88},
    {325.0, 25.0, 37.5, 32.6, 0.94},
    {331.0, 28.8, 29.0, 29.5, 0.94},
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
    std::array<std::array<double, kCrownFlightKeys.size()>, 4> channel{};
    constexpr std::size_t n = kCrownFlightKeys.size();
    for (std::size_t i = 0; i < n; ++i) {
        const CrownKey& k = kCrownFlightKeys[i];
        time[i] = k.t;
        channel[0][i] = k.radius; channel[1][i] = k.height; channel[2][i] = k.aim; channel[3][i] = k.fov;
    }
    std::array<double, 4> value{};
    for (std::size_t c = 0; c < 4; ++c)
        value[c] = film_flight_detail::spline(time.data(), channel[c].data(), n,
            (channel[c][1] - channel[c][0]) / (time[1] - time[0]),
            (channel[c][n - 1] - channel[c][n - 2]) / (time[n - 1] - time[n - 2]), t).value;
    return {t, value[0], value[1], value[2], value[3]};
}

} // namespace boo
