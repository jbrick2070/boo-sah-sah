"""Fail when the source TLAS filtering or BLAS opacity contract changes."""
from pathlib import Path
import re
s = re.sub(r"\s+", "", Path("src/render/trilogy_renderer.cpp").read_text())
contracts = [
    "bool isCutoutMaterial(uint32_t m) noexcept {return m==29u || m==36u;}",
    "g.Flags=isCutoutMaterial(sub.material)?D3D12_RAYTRACING_GEOMETRY_FLAG_NONE:D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE;",
    "if(useRt&&!part.rasterOnly)",
    "const bool glass=(m==3||m==4||m==18||m==21||m==35||m==40);",
    "ray.InstanceID=id;ray.InstanceMask=glass?2u:1u;ray.Flags=D3D12_RAYTRACING_INSTANCE_FLAG_TRIANGLE_CULL_DISABLE;",
]
for contract in contracts:
    if re.sub(r"\s+", "", contract) not in s:
        raise SystemExit("Windows ray contract changed: " + contract)
