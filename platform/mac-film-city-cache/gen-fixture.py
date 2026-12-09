#!/usr/bin/env python3
"""Adapt the pinned city Metal fixture to use cached geometry/instances."""
from pathlib import Path
import sys
text=Path('platform/mac-film-original-city/fixture.mm').read_text()
include='#include "CityPacking.hpp"'
old='    macfilm::originalcity::Packed packed;ok=macfilm::originalcity::pack(*catalog,eval,packed,why);need(ok,why.c_str());'
new='''    auto borrowed=std::shared_ptr<const boo::scene::Catalog>(&*catalog,[](const boo::scene::Catalog*){});
    auto geometry=macfilm::citycache::Geometry::create(borrowed,why);need(bool(geometry),why.c_str());
    macfilm::citycache::Frame cached;ok=geometry->prepare(eval,cached,why);need(ok,why.c_str());
    // The standalone fixture API owns vectors; production would upload the
    // immutable geometry once and only replace per-frame instances/batches.
    macfilm::originalcity::Packed packed;
    packed.vertices=geometry->vertices();packed.indices=geometry->indices();packed.firstIndices=geometry->firstIndices();
    packed.instances=cached.instances;packed.batches=cached.batches;
    packed.skippedGlass=cached.skippedGlass;packed.skippedCutout=cached.skippedCutout;packed.skippedRay=cached.skippedRay;
    for(const auto& b:packed.batches)for(uint32_t i=0;i<b.count;++i)packed.counts.push_back(b.vertexCount);'''
if text.count(include)!=1 or text.count(old)!=1:raise SystemExit('Source fixture changed; review cached adapter')
text=text.replace(include,include+'\n#include "../mac-film-city-cache/CityCache.hpp"').replace(old,new)
Path(sys.argv[1]).write_text(text)
