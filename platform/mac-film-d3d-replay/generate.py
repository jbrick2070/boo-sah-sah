#!/usr/bin/env python3
"""Adapt the validated D3D source fixture without changing the source renderer."""
from pathlib import Path
import sys
s=(Path(__file__).resolve().parent.parent/'mac-film-shader-batch/mesh-d3d.cpp').read_text()
def replace(old,new):
 global s
 if s.count(old)!=1:raise SystemExit('Fixture source drift: '+old[:100])
 s=s.replace(old,new)
replace('#include <algorithm>','#include <algorithm>\n#include <array>\n#include <cmath>\n#include <limits>')
replace('constexpr UINT W = 320, H = 180;','constexpr UINT W = 640, H = 360;')
replace('dsv = heap(D3D12_DESCRIPTOR_HEAP_TYPE_DSV, 1, false);','dsv = heap(D3D12_DESCRIPTOR_HEAP_TYPE_DSV, 2, false);')
replace('pd.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ALL;','pd.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ZERO;')
replace('pd.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_LESS_EQUAL;','pd.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_EQUAL;')
replace('''            dev->CreateShaderResourceView(r.Get(), &sd, handle(srv, n));
        };
        bufSRV(0, read("orchid-vertices.bin"), 64);
        bufSRV(1, read("orchid-indices.bin"), 4);
        bufSRV(8, read("orchid-instances.bin"), 112);
        bufSRV(9, read("orchid-offsets.bin"), 4);''','''            dev->CreateShaderResourceView(r.Get(), &sd, handle(srv, n));
            return r;
        };
        const auto vertexBytes=read("vertices.bin"),indexBytes=read("indices.bin"),
                   instanceBytes=read("instances.bin"),offsetBytes=read("offsets.bin"),
                   countBytes=read("counts.bin"),maskBytes=read("masks.bin");
        auto rayVertices=bufSRV(0,vertexBytes,64);
        auto rayIndices=bufSRV(1,indexBytes,4);
        bufSRV(8,instanceBytes,112);
        bufSRV(9,offsetBytes,4);''')
replace('''            } else if (name) {
                disk = read(assets / name);''','''            } else if (n == 3 && !name) {
                w=320;h=180;fmt=DXGI_FORMAT_R16G16B16A16_FLOAT;disk=read("tensor.rgba16f");
                must(disk.size()==size_t(w)*h*8,"Tensor dimensions or format differ");
            } else if (name) {
                disk = read(assets / name);''')
i=s.index('        R snap[2];')
s=s[:i]+'        #include "replay.inc"\n    } catch (const std::exception &e) {\n        fprintf(stderr,"D3D replay failed: %s\\n",e.what());\n        return 1;\n    }\n}\n'
Path(sys.argv[1]).write_text(s)
