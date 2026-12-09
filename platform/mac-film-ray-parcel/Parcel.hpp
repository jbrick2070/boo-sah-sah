#pragma once
#include "../mac-film-ray-atlas/RayAtlas.hpp"
#include <filesystem>
namespace macfilm::rays {
// Isolated provider for the original Taipei parcel hardware. The baked source
// track is required and validated; this does not enable it in the player.
std::shared_ptr<const GeneratedGeometry> makeParcel(const std::filesystem::path& assetRoot,
                                                   std::string& error);
// Preserve existing provider packet order and append parcel geometry with
// adjusted mesh IDs. A failed child returns no packets.
std::shared_ptr<const GeneratedGeometry> appendParcel(std::shared_ptr<const GeneratedGeometry> existing,
                                                      const std::filesystem::path& assetRoot,
                                                      std::string& error);
}
