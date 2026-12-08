#!/usr/bin/env python3
"""Extract the upstream orbital shader into a standalone SPIR-V build unit."""
from pathlib import Path
import sys

source = Path("assets/shaders/m2_mesh.hlsl").read_text()
def region(start, end):
    if source.count(start) != 1 or end not in source[source.index(start):]:
        raise SystemExit("Upstream orbital shader changed; review extraction")
    first = source.index(start)
    return source[first:source.index(end, first)]

helpers = region("float3 norm(float3 v)", "float interleavedGradientNoise(")
orbital = region("struct OrbitalHit {", "struct SkyOut {")
wrapper = '''
struct OrbitalOutput { float4 color : SV_Target0; float distance : SV_Target1; };
OrbitalOutput PSOrbital(float2 uv : TEXCOORD0) {
    float2 p = uv * float2(2.0,-2.0) + float2(-1.0,1.0);
    OrbitalOutput result;
    result.color = float4(orbitalView(float2(p.x*aspect,p.y)),1.0);
    result.distance = 3200.0;
    return result;
}
'''
prefix = '''cbuffer OrbitalCB : register(b0) { float time; float aspect; uint height; uint interFlags; };
static const float kTwoPi = 6.28318530;
bool liteMode() { return (interFlags & (1u << 20u)) != 0u; }
'''
Path(sys.argv[1]).write_text(prefix + helpers + orbital + wrapper)
