#include <metal_stdlib>
using namespace metal;

struct Particle { float4 positionAge; float4 velocityKind; };
struct Params { uint count, seed; float time, reveal; uint mode, substeps; };

kernel void authoredParticles(device Particle* out [[buffer(0)]], constant Params& p [[buffer(1)]],
                              uint id [[thread_position_in_grid]]) {
    if (id >= p.count) return;
    uint h = (id ^ p.seed) * 0x2C9277B5u + 0xAC564B05u;
    h = (h ^ (h >> 16)) * 277803737u;
    uint h2 = h * 1664525u + 1013904223u;
    float a = float(h & 65535u) / 65536.0f, b = float(h >> 16) / 65536.0f;
    float c = float(h2 & 65535u) / 65536.0f, d = float(h2 >> 16) / 65536.0f;
    float3 position, velocity;
    float age, kind;
    if (p.mode != 0) {
        float progress = fma(p.time, 0.04f, a);
        age = progress - floor(progress);
        float theta = fma(p.time, 0.24f, fma(age, 12.566370964050293f, (id & 4u) ? 3.1415927410125732f : 0.0f));
        float ct = cos(theta), st = sin(theta);
        float phi = b * 6.2831854820251465f;
        float disk = sqrt(c) * 0.24f;
        float hr = fma(disk, cos(phi), 2.9f);
        float hy = fma(disk, sin(phi), fma(age, 6.2f, 2.95f));
        phi = fma(p.time, 0.72f, phi);
        float cp = cos(phi), sp = sin(phi);
        float minor = fma(d, 0.12f, 0.78f);
        float rr = fma(minor, cp, 3.75f), ry = fma(minor, sp, 5.55f);
        float phase = p.time * 0.35f;
        float w = fma(cos(phase), -0.5f, 0.5f), wr = sin(phase) * 0.175f;
        float dr = rr - hr, dy = ry - hy;
        float radius = fma(w, dr, hr);
        position = float3(radius * ct, fma(w, dy, hy), fma(radius, st, 5.5f));
        float azimuth = radius * 0.7426548004150391f;
        float ms = minor * 0.72f * w;
        float radial = fma(ms, -sp, wr * dr);
        velocity = float3(fma(radial, ct, -azimuth * st),
                          fma(ms, cp, fma(wr, dy, (1.0f - w) * 0.248f)),
                          fma(radial, st, azimuth * ct));
        kind = ((id & 3u) == 0u) ? 0.32f : fma(d, 0.45f, 0.55f);
    } else if ((id & 7u) < 3u) {
        float phase = fma(p.time, 0.11f, a);
        age = phase - trunc(phase);
        float angle = fma(b, 6.2831854820251465f, p.time * 0.55f);
        float radius = fma(c, 2.5f, 2.65f), ct = cos(angle), st = sin(angle);
        float baseY = fma(d, 8.4f, 1.2f), orchidY = fma(d, 5.2f, 5.2f);
        float baseZ = fma(a, 15.0f, -9.0f), orchidZ = fma(st, radius, 5.5f);
        position = float3(ct * radius, fma(p.reveal, orchidY-baseY, baseY), fma(p.reveal, orchidZ-baseZ, baseZ));
        velocity = float3(-st * 1.35f, 0.65f, ct * 1.35f);
        kind = fma(d, 0.45f, 0.55f);
    } else {
        float phase = fma(p.time, 0.28f, a);
        age = phase - trunc(phase);
        position = float3(fma(b, 10.4f, -5.2f), fma(1.0f-age, 13.0f, 0.12f), fma(c, 23.0f, -13.5f));
        velocity = float3(fma(d, 0.25f, 0.30f), -6.2f, -0.8f);
        kind = 0.2f;
    }
    for (uint i = 0; i < p.substeps; ++i) {
        float3 s = fma(position, float3(0.75f), float3(p.time));
        float3 curl = float3(sin(s.y)-cos(s.z), sin(s.z)-cos(s.x), sin(s.x)-cos(s.y));
        float dx = position.x, dz = position.z - 5.5f;
        float inverse = 1.0f / fma(dz, dz, dx*dx + 1.0f);
        float swirlX = -dz * inverse, swirlZ = dx * inverse;
        velocity.x = fma(swirlX, 0.25f, fma(curl.x, 0.18f, velocity.x * 0.985f));
        velocity.y = fma(curl.y, 0.15f, velocity.y * 0.995f);
        velocity.z = fma(swirlZ, 0.25f, fma(curl.z, 0.18f, velocity.z * 0.985f));
        position = fma(velocity, float3(0.016f), position);
        if (position.y < 0.04f) { position.y = 0.04f; velocity.y = abs(velocity.y) * 0.30f; }
    }
    out[id] = Particle{float4(position, age), float4(velocity, kind)};
}
