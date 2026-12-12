#include "m1_taipei_slice.hlsl"

VSOut previewVertex(uint vertex : SV_VertexID)
{
    VSOut output;
    output.uv = float2((vertex << 1u) & 2u, vertex & 2u);
    output.position = float4(output.uv * float2(2, -2) + float2(-1, 1), 0, 1);
    return output;
}

