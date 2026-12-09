RaytracingAccelerationStructure scene : register(t0);
cbuffer Input : register(b0) { float4 originMin; float4 directionMax; };
RWStructuredBuffer<uint4> result : register(u0);

[numthreads(1,1,1)]
void main() {
    RayDesc ray;
    ray.Origin = originMin.xyz;
    ray.TMin = originMin.w;
    ray.Direction = directionMax.xyz;
    ray.TMax = directionMax.w;
    RayQuery<RAY_FLAG_SKIP_PROCEDURAL_PRIMITIVES> query;
    query.TraceRayInline(scene, RAY_FLAG_NONE, 1, ray);
    while (query.Proceed()) {}
    uint type = query.CommittedStatus();
    result[0] = type == COMMITTED_TRIANGLE_HIT
        ? uint4(type, query.CommittedInstanceID(), asuint(query.CommittedRayT()), query.CommittedPrimitiveIndex())
        : uint4(0, 0, 0, 0);
}
