#!/usr/bin/env python3
"""Reuse the existing raster fixture's D3D12 maps, draw constants and readback; refuse anchor drift."""
import pathlib,sys
here=pathlib.Path(__file__).resolve().parent
s=(here.parent/'mac-film-shader-batch/mesh-d3d.cpp').read_text()
def change(old,new):
    global s
    if s.count(old)!=1:raise ValueError('Unexpected raster fixture at '+old[:80])
    s=s.replace(old,new)
change('        R snap[2];','        #include "acceleration-d3d.inc"\n        R snap[2];')
change('        ComPtr<ID3D12PipelineState> skyPipe, glassPipe;','''        ComPtr<ID3D12PipelineState> frameSky,skyPipe,glassPipe;
        auto skyVS=read("../sky-vs.cso"),skyPS=read("../out/PSRaySky.dxil");auto skyDesc=pd;
        skyDesc.VS={skyVS.data(),skyVS.size()};skyDesc.PS={skyPS.data(),skyPS.size()};skyDesc.DepthStencilState.DepthWriteMask=D3D12_DEPTH_WRITE_MASK_ZERO;
        ck(dev->CreateGraphicsPipelineState(&skyDesc,IID_PPV_ARGS(&frameSky)),"Original RT sky");
''')
change('        cmd->SetGraphicsRoot32BitConstants(0, 40, scene.data(), 0);','''        uint32_t flags=word(scene,33)|16u;std::memcpy(scene.data()+132,&flags,4);
        cmd->SetGraphicsRoot32BitConstants(0,40,scene.data(),0);''')
change('        drawAll();\n        if (glass) {','''        drawAll();
        cmd->SetPipelineState(frameSky.Get());cmd->DrawInstanced(3,1,0,0);
        if(glass){''')
change('        std::vector<UINT> readSlots = {0u, 1u, 7u};','        std::vector<UINT> readSlots = {0u,1u,2u,3u,4u,5u,6u,7u,8u};')
# The source renderer performs a depth-only cutout/solid prepass, then tests equal without writing depth.
change('if (cut || facade || glass) {\n            auto pre = pd;', 'if (true) {\n            auto pre = pd;')
change('pre.PS = (facade || glass)', 'pre.PS = !fs::exists("cut.tag")')
change('if (cut || facade || glass) {\n            cmd->OMSetRenderTargets(0, nullptr, FALSE, &dh);','if (true) {\n            cmd->OMSetRenderTargets(0, nullptr, FALSE, &dh);')
change('float clear[] = {-1, -1, -1, -1};','float clear[]={0,0,0,0};')
a=s.index('            std::ofstream out(std::string(cropped');b=s.index('            for (UINT y',a)
s=s[:a]+'''            std::ofstream out((mode=="masked" ? "masked-d3d-" : "d3d-")+std::to_string(readSlots[i])+".bin",std::ios::binary);
'''+s[b:]
pathlib.Path(sys.argv[1]).write_text(s)
