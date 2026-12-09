#pragma once
#include "../mac-scene-evaluator/ScenePackets.hpp"
#include <array>
#include <string>
namespace macfilm::lights {
// Atomic source-table build and validation. A failure leaves out empty and
// must never enable the shader flag or bind these buffers.
bool build(const boo::scene::Catalog& catalog,boo::CityPracticalLightTable& out,std::string& error);
bool validate(const boo::CityPracticalLightTable& table,std::string& error);
// Matches the portable portion of the original raster flag condition. Modes
// requiring unavailable resources or benchmark state fail closed.
bool enabled(uint32_t act,uint32_t show,uint32_t flags,const std::array<uint32_t,3>& counts) noexcept;
}

#include "PracticalLights.inc"
