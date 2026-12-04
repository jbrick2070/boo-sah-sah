#pragma once

#include "boo/results_benchmark.hpp"
#include <filesystem>
#include <string>
#include <string_view>

struct HWND__;
namespace boo {
struct ResultCard;
struct RenderTestImage;
enum class ResultsSaveStatus { Cancelled, Saved, Failed };
enum class ResultsSaveKind { Picture, Text };

// Writes one immutable result via a verified, same-directory atomic replacement.
// Requires an initialized COM apartment for picture rendering.
bool writeResultsFile(const std::filesystem::path& file, const ResultCard& card,
                      std::wstring_view language, bool rtl, ResultsSaveKind kind,
                      const RenderTestImage* image = nullptr);
// Atomically writes a unique result file inside `directory` without ever overwriting an existing file.
// Returns the written file path on success, or an empty path on failure.
std::filesystem::path writeUniqueResultsFileInDirectory(
    const std::filesystem::path& directory, const ResultCard& card,
    std::wstring_view language, bool rtl, ResultsSaveKind kind, BenchmarkMode mode,
    const RenderTestImage* image = nullptr);
// Same as above, targeting Pictures\BOO SAH SAH\Results (called on a background STA thread).
std::filesystem::path writeUniqueResultsFile(
    const ResultCard& card, std::wstring_view language, bool rtl,
    ResultsSaveKind kind, BenchmarkMode mode, const RenderTestImage* image = nullptr);
// Called on a dedicated STA for the native picker and offline software rendering.
ResultsSaveStatus pickAndSaveResults(HWND__* owner, const ResultCard& card,
                                    const std::wstring& language, bool rtl, const std::wstring& title,
                                    ResultsSaveKind kind, BenchmarkMode mode, const RenderTestImage* image = nullptr);
} // namespace boo
