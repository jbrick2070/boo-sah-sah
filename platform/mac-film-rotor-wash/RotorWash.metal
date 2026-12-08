#include <metal_stdlib>
using namespace metal;
// Full-detail rotor wash source: VSLiveParticles' Shenzhen-specific branch.
// These layouts match FilmParticles.metal; the simulation and fragment entry
// points are linked separately so the metallib has no duplicate functions.
struct Particle { float4 positionAge; float4 velocityKind; };
struct ParticleScene { float4 eyeFov, rightAspect, upTime, forwardReveal; uint4 dimensionsFlags; float4 pulse; };
struct VSParticleOut { float4 position [[position]]; float2 quadUv; float4 colorAndKind; float rayDist; float energyScale; };
#define gCamEye scene.eyeFov.xyz
#define gFovY scene.eyeFov.w
#define gCamRight scene.rightAspect.xyz
#define gAspect scene.rightAspect.w
#define gCamUp scene.upTime.xyz
#define gFilmTime scene.upTime.w
#define gCamForward scene.forwardReveal.xyz
#define gSceneFlags scene.dimensionsFlags.z
float3 rotorSafeNormalize(float3 v) { return v*rsqrt(max(dot(v,v),1e-12f)); }
struct RotorWash { float4 hubs[6]; float4 axisMotion; };
VSParticleOut rotorWashCore(uint vertId,uint instId,const device Particle* gInParticles,constant ParticleScene& scene,constant RotorWash& wash)
{
    VSParticleOut o = {};
    uint detail = min((gSceneFlags >> 8u) & 3u, 2u);
    uint segments = 24u + 8u * detail;
    uint strands = 1u + detail;
    uint layerSize = 6u * strands * segments;
    if (instId >= 2u * layerSize) return o;

    bool surface = instId >= layerSize;
    uint strip = (instId % layerSize) / segments;
    uint rotor = strip / strands;
    uint strand = strip % strands;
    // Adjacent quads sample the exact same endpoint, even after a direct seek.
    const float2 ends[6] = {
        float2(-1,0),float2(1,0),float2(-1,1),float2(-1,1),float2(1,0),float2(1,1)
    };
    float2 end = ends[vertId % 6u];
    float u = (float(instId % segments) + end.y) / float(segments);
    float3 hub = wash.hubs[rotor].xyz;
    float3 axis = wash.axisMotion.xyz;
    float motion = wash.axisMotion.w;
    float clock = gFilmTime * motion;
    float spin = (rotor & 1u) != 0u ? -1.0 : 1.0;
    // The CUDA vortex and HLSL substitute each advect one sample for this strand.
    float3 flow = gInParticles[61u * strip + 13u].velocityKind.xyz;
    float phase = 2.13 * float(rotor) + (2.0f*M_PI_F) * float(strand) / float(strands) +
                  0.16 * clamp(flow.x, -1.0, 1.0) * motion;
    float3 center, widthAxis;
    float opacity, width;

    // Find the rotor axis' footprint on the wet deck or the canal underneath.
    const float2 padCenter = float2(0.0, -2.0);
    float lift = max(-axis.y, 0.25);
    float padTravel = max(0.0, (hub.y - 3.73) / lift);
    float2 padFoot = hub.xz + axis.xz * padTravel;
    bool onPad = distance(padFoot, padCenter) < 4.78;
    float travel = onPad ? padTravel : max(0.0, (hub.y + 1.04) / lift);
    if (surface)
    {
        float contact = 1.0 - smoothstep(1.6, 6.0, travel);
        if (contact <= 0.0001) return o;
        float cycle = fract(clock * 0.30 + float(strand) / float(strands) + 0.09 * float(rotor));
        float angle = (2.0f*M_PI_F) * u + phase;
        widthAxis = float3(cos(angle), 0, sin(angle));
        float radius = 0.25 + cycle * (1.35 + 0.70 * wash.hubs[rotor].w);
        center = hub + axis * travel + widthAxis * radius;
        float edge = onPad ? 1.0 - smoothstep(4.48, 4.78, distance(center.xz, padCenter)) : 1.0;
        opacity = edge * contact * sin(3.14159 * cycle) * (0.50 + 0.24 * cos(2.0 * angle - phase));
        width = 0.023 + 0.030 * cycle;
    }
    else
    {
        float3 side = rotorSafeNormalize(cross(axis, float3(0,0,1)));
        float3 across = cross(axis, side);
        float angle = phase + spin * (0.92 * clock + 4.8 * u);
        float3 radial = side * cos(angle) + across * sin(angle);
        float radius = wash.hubs[rotor].w * (0.98 - 0.35 * u);
        float trail = min(2.65, travel);
        center = hub + axis * (0.13 + (trail - 0.13) * u) + radial * radius;
        float3 tangent = axis * (trail - 0.13) +
                         spin * 4.8 * radius * (-side * sin(angle) + across * cos(angle)) -
                         radial * (0.35 * wash.hubs[rotor].w);
        widthAxis = rotorSafeNormalize(cross(center - gCamEye, tangent));
        opacity = sin(3.14159 * u) * (0.50 - 0.14 * u);
        width = 0.014 + 0.029 * u;
    }

    float3 rel = center + end.x * width * widthAxis - gCamEye;
    float z = dot(rel, gCamForward);
    if (z < 0.18 || z >= 52.0) return o;
    float tanHalfFov = tan(0.5 * gFovY);
    o.position = float4(dot(rel,gCamRight) / (gAspect * tanHalfFov), dot(rel,gCamUp) / tanHalfFov, 0.5 * z, z);
    o.quadUv = float2(end.x, u);
    float hue = 0.5 + 0.5 * cos(phase + 3.0 * u + 0.23 * clock);
    o.colorAndKind = float4(mix(float3(0.10,0.78,0.76), float3(0.64,0.27,0.82), hue), 2.0);
    o.rayDist = length(rel);
    o.energyScale = opacity;
    return o;
}

vertex VSParticleOut filmRotorWashVertex(uint vertId [[vertex_id]],uint instId [[instance_id]],
        const device Particle* particles [[buffer(0)]],constant ParticleScene& scene [[buffer(1)]],constant RotorWash& wash [[buffer(2)]]) {
    return rotorWashCore(vertId,instId,particles,scene,wash);
}
struct RotorVertexProbe { uint vertexId,instanceId; };
kernel void filmRotorWashReference(const device Particle* particles [[buffer(0)]],constant ParticleScene& scene [[buffer(1)]],
        constant RotorWash& wash [[buffer(2)]],const device RotorVertexProbe* probes [[buffer(3)]],device float4* result [[buffer(4)]],uint id [[thread_position_in_grid]]) {
    VSParticleOut v=rotorWashCore(probes[id].vertexId,probes[id].instanceId,particles,scene,wash);
    result[id*3]=v.position;result[id*3+1]=float4(v.quadUv,v.rayDist,v.energyScale);result[id*3+2]=v.colorAndKind;
}
