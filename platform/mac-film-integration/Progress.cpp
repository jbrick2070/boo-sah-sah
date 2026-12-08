#include <filesystem>
namespace boo {
// The experimental offscreen harness has no startup progress window.
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
}
