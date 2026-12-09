#!/usr/bin/env python3
"""Use cached GPU leases in the source city render fixture."""
from pathlib import Path
import subprocess,sys
p=Path(sys.argv[1])
subprocess.run([sys.executable,'platform/mac-film-city-cache/gen-fixture.py',str(p)],check=True)
s=p.read_text()
include='#include "../mac-film-city-cache/CityCache.hpp"'
old='''    auto verts=mk(packed.vertices.data(),packed.vertices.size()*sizeof(boo::BmeshVertex));auto indices=mk(packed.indices.data(),packed.indices.size()*4);
    auto instances=mk(packed.instances.data(),packed.instances.size()*sizeof(macfilm::originalcity::InstanceData));auto first=mk(packed.firstIndices.data(),packed.firstIndices.size()*4);'''
new='''    auto gpu=macfilm::citycache::MetalCityBuffers::create(device,geometry,why);need(bool(gpu),why.c_str());
    auto preparedFrame=std::make_shared<const macfilm::citycache::Frame>(cached);auto lease=gpu->stage(preparedFrame,why);need(bool(lease),why.c_str());
    auto verts=lease->vertices(),indices=lease->indices(),instances=lease->instances(),first=lease->firstIndices();'''
draw='''        if(batched)for(auto& b:packed.batches)draw(b.first,b.count,b.vertexCount);else for(uint32_t i=0;i<packed.counts.size();++i)draw(i,1,packed.counts[i]);'''
replace='''        if(batched) {
            macfilm::citycache::MetalCitySlots slots{slot(@"VSMain",@"vertices",@"buffer"),slot(@"VSMain",@"indices",@"buffer"),slot(@"VSMain",@"sceneInstances",@"buffer"),slot(@"VSMain",@"meshFirstIndices",@"buffer"),slot(@"VSMain",@"Draw",@"buffer"),slot(@"PSMain",@"Draw",@"buffer")};
            need(lease->encode(cmd,enc,slots,kitData,why),why.c_str());
        } else for(uint32_t i=0;i<packed.counts.size();++i)draw(i,1,packed.counts[i]);'''
if s.count(include)!=1 or s.count(old)!=1 or s.count(draw)!=1:raise SystemExit('City fixture ABI changed; review GPU lease adapter')
p.write_text(s.replace(include,include+'\n#include "../mac-film-city-cache/MetalCityBuffers.hpp"').replace(old,new).replace(draw,replace))
