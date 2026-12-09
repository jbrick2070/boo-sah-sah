#pragma once
#include "../mac-film-ray-atlas/RayAtlas.hpp"
namespace macfilm::rays {
// Includes the original closed rigid geometry for airliners, the courier,
// localized blimp, relay, police helicopter, and both mechanical lift pairs.
std::shared_ptr<const GeneratedGeometry> makeFilmVehicles(std::string_view languageTag,
                                                          bool enableCorridorJets, std::string &error);
} // namespace macfilm::rays
