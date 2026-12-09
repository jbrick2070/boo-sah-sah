#pragma once
#include "../mac-film-ray-atlas/RayAtlas.hpp"
namespace macfilm::rays {
// Includes the original closed rigid geometry for airliners, the courier,
// localized blimp, relay, police helicopter, and both mechanical lift pairs.
std::shared_ptr<const GeneratedGeometry> makeFilmVehicles(std::string_view languageTag,
                                                          bool enableCorridorJets, std::string &error);
// Optional source city-motion solids are paired with the raster scene; wakes
// and traffic remain raster-only. These packets require the validated camera.
std::shared_ptr<const GeneratedGeometry> makeFilmVehicles(std::string_view languageTag,
                                                          bool enableCorridorJets, bool includeCityMotion,
                                                          std::string &error);
} // namespace macfilm::rays
