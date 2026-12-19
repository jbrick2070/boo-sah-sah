#include "boo/results_card.hpp"
#include "boo/render_test_image.hpp"
#include "boo/results_export.hpp"
#include "boo/results_reference.hpp"
#include "boo/ui_text.hpp"
#include "../src/app/results_export_transaction.hpp"
#include <windows.h>
#include <sddl.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <fstream>
#include <iostream>
#include <limits>
#include <tuple>
#include <vector>

namespace {
unsigned failures{};
void check(bool value, int line) {
    if (!value) { ++failures; std::cerr << "results card check failed at line " << line << '\n'; }
}
#define CHECK(value) check((value), __LINE__)

std::wstring field(const boo::ResultCard& card, boo::ResultText key, size_t column = 0) {
    for (const auto& row : card.rows) if (row.label == boo::resultText(key)) return row.values.at(column).text;
    return {};
}

namespace fs = std::filesystem;
std::string read(const fs::path& p) {
    std::ifstream file(p, std::ios::binary);
    return {std::istreambuf_iterator<char>(file), {}};
}
void inspectPng(const fs::path& p) {
    using Microsoft::WRL::ComPtr;
    const auto file = read(p);
    CHECK(file.starts_with("\x89PNG\r\n\x1a\n"));
    bool end = false;
    for (size_t i = 8; i < file.size();) {
        if (file.size() - i < 12) { CHECK(false); return; }
        const auto byte = [&](size_t n) { return static_cast<unsigned char>(file[i+n]); };
        const size_t length = (size_t(byte(0)) << 24) | (size_t(byte(1)) << 16) | (size_t(byte(2)) << 8) | byte(3);
        auto type = file.substr(i+4,4);
        CHECK(type == "IHDR" || type == "IDAT" || type == "IEND");
        if (file.size()-i-12 < length || end) { CHECK(false); return; }
        end = type == "IEND";
        i += length+12;
    }
    CHECK(end);
    ComPtr<IWICImagingFactory> wic;
    ComPtr<IWICBitmapDecoder> decoder;
    ComPtr<IWICBitmapFrameDecode> image;
    ComPtr<IWICFormatConverter> rgb;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic))) ||
        FAILED(wic->CreateDecoderFromFilename(p.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnLoad, &decoder)) ||
        FAILED(decoder->GetFrame(0, &image)) || FAILED(wic->CreateFormatConverter(&rgb)) ||
        FAILED(rgb->Initialize(image.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone,
                               nullptr, 0, WICBitmapPaletteTypeCustom))) { CHECK(false); return; }
    UINT w{}, h{};
    CHECK(SUCCEEDED(rgb->GetSize(&w, &h)) && w == 1280 && h > 400 && h <= 8192);
    if (!w || !h || w > 2048 || h > 8192) return;
    std::vector<BYTE> pixels(size_t(w)*h*4);
    CHECK(SUCCEEDED(rgb->CopyPixels(nullptr, w*4, static_cast<UINT>(pixels.size()), pixels.data())));
    size_t textRows = 0;
    for (UINT y = 15; y < h; ++y) {
        bool ink = false;
        for (UINT x = 0; x < w; ++x) {
            const size_t offset = (size_t(y)*w+x)*4;
            if (pixels[offset] >= 96 || pixels[offset+1] >= 96 || pixels[offset+2] >= 96) continue;
            CHECK(x >= 30 && x < w-30 && y >= 30 && y < h-30);
            ink = true;
        }
        if (ink) ++textRows;
    }
    CHECK(textRows > 200);
}

void singleSaveTests(const boo::ResultsDialogContext& viewer, const boo::BenchmarkSnapshot& snapshot) {
    GUID id{}; wchar_t unique[40]{};
    if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id, unique, 40)) { CHECK(false); return; }
    const fs::path folder = fs::temp_directory_path() / (std::wstring(L"BooResultsTest-")+unique);
    if (!fs::create_directory(folder)) { CHECK(false); return; }
    const auto txt = folder/L"results.txt", png = folder/L"results.png";
    const auto tested = [&](const boo::ResultCard& card, const wchar_t* locale, bool rtl) {
        CHECK(boo::writeResultsFile(txt, card, locale, rtl, boo::ResultsSaveKind::Text));
        const auto bytes = read(txt);
        CHECK(!bytes.empty() && bytes.size() <= 8192);
        const auto n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes.data(), static_cast<int>(bytes.size()), nullptr, 0);
        std::wstring decoded(n, L'\0');
        MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes.data(), static_cast<int>(bytes.size()), decoded.data(), n);
        CHECK(boo::resultsCardText(card) == decoded);
        CHECK(boo::writeResultsFile(png, card, locale, rtl, boo::ResultsSaveKind::Picture));
        inspectPng(png);
    };
    auto& strings = boo::UiStrings::instance();
    const auto english = boo::makeResultsCard(viewer, snapshot);
    tested(english, L"en-US", false);
    auto before = read(png);
    CHECK(strings.load("assets/strings", "ar-SA"));
    const auto arabic = boo::makeResultsCard(viewer, snapshot);
    CHECK(strings.rightToLeft() && arabic.title != english.title);
    tested(arabic, L"ar-SA", true);
    CHECK(before != read(png));
    strings.clear();
    auto oversized = english;
    oversized.note.assign(8193,L'0');
    const auto originalText = read(txt);
    CHECK(!boo::writeResultsFile(txt, oversized, L"en-US", false, boo::ResultsSaveKind::Text));
    CHECK(read(txt) == originalText);
    // A partial stage must be removed without replacing the previous file.
    CHECK(!boo::detail::publishResultsFile(txt, [&](const fs::path& stage) {
        std::ofstream(stage) << "partial";
        SetLastError(ERROR_DISK_FULL);
        return false;
    }));
    CHECK(read(txt) == originalText);
    CHECK(std::distance(fs::directory_iterator(folder), fs::directory_iterator()) == 2);
    fs::remove(txt);
    fs::remove(png);
    fs::remove(folder);
}
}

int main() {
    using namespace boo;
    using T = ResultText;
    ResultsDialogContext viewer;
    viewer.adapter.luidLow = 987654321;
    viewer.vendorId = 0x10de;
    viewer.deviceId = 0x28a0;
    viewer.hardware = {ResultsCpuModel::IntelCoreI9_13900H, ResultsNpuModel::NoneDetected};
    viewer.startup.coldSeconds = 0.0;
    viewer.startup.thisLaunchCold = true;
    viewer.startup.measuredThisLaunch = true;
    BenchmarkSnapshot s;
    CHECK(s.protocol == kBenchmarkProtocol);
    // Explicitly stamp protocol 1 for the historical compatibility fixture so all
    // reference-comparison assertions remain valid even when kBenchmarkProtocol advances.
    s.protocol = 1u;
    s.stage = BenchmarkStage::Finished;
    s.warmupCount = kResultsWarmupCount;
    s.measuredCount = kResultsMeasuredCount;
    s.outcome = ResultsOutcome::Completed;
    s.width = s.inputWidth = 1280;
    s.height = s.inputHeight = 720;
    s.driverVersion = (32ULL << 48) | (5ULL << 32) | (12ULL << 16) | 3456;
    s.medianMs = 1;
    s.worstMs = 3;
    s.evidence[0] = BenchmarkEvidence::FilmGpu;
    s.evidence[1] = BenchmarkEvidence::RasterGpu;
    s.evidence[static_cast<size_t>(BenchmarkFeature::Director)] = BenchmarkEvidence::ScriptedCpu;
    s.power = BenchmarkPower::Mains;
    s.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] = BenchmarkEvidence::Off;
    // The legacy IDs and reference data are a compatibility contract for
    // earlier benchmark results, independent of the new render test.
    static_assert(static_cast<uint32_t>(BenchmarkMode::Raster) == 0);
    static_assert(static_cast<uint32_t>(BenchmarkMode::PathTracing) == 1);
    static_assert(static_cast<uint32_t>(BenchmarkMode::DlssQuality) == 2);
    for (const auto& expected : {std::tuple{BenchmarkMode::Raster, 1280u, 720u, 0.5819, 0.6006},
                                 std::tuple{BenchmarkMode::PathTracing, 1280u, 720u, 4.0999, 5.0287},
                                 std::tuple{BenchmarkMode::DlssQuality, 853u, 480u, 0.9440, 1.3090}}) {
        const auto [mode, inputWidth, inputHeight, median, worst] = expected;
        auto legacy = s;
        legacy.mode = mode;
        legacy.inputWidth = inputWidth;
        legacy.inputHeight = inputHeight;
        legacy.evidence[static_cast<size_t>(BenchmarkFeature::Lighting)] =
            mode == BenchmarkMode::PathTracing ? BenchmarkEvidence::PathTracingGpu : BenchmarkEvidence::RasterGpu;
        legacy.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] =
            mode == BenchmarkMode::DlssQuality ? BenchmarkEvidence::DlssGpu : BenchmarkEvidence::Off;
        const auto* reference = resultsReferenceFor(legacy);
        CHECK(reference != nullptr);
        if (reference) {
            CHECK(reference->snapshot.mode == mode);
            CHECK(reference->snapshot.width == 1280 && reference->snapshot.height == 720);
            CHECK(reference->snapshot.inputWidth == inputWidth && reference->snapshot.inputHeight == inputHeight);
            CHECK(reference->snapshot.warmupCount == 30 && reference->snapshot.measuredCount == 180);
            CHECK(reference->snapshot.medianMs == median && reference->snapshot.worstMs == worst);
        }
    }
    {
        auto tour = s;
        tour.mode = BenchmarkMode::FilmTour;
        tour.tourFramesDone = kFilmTourSceneCount * (kFilmTourWarmupCount + kFilmTourMeasuredCount);
        tour.medianMs = 2.0;
        for (size_t i = 0; i < kFilmTourSceneCount; ++i) {
            tour.tourMediansMs[i] = double(i + 1);
            tour.tourWorstMs[i] = double(i + 2);
        }
        const auto card = makeResultsCard(viewer, tour);
        CHECK(card.headings[2] == resultText(T::Reference));
        CHECK(field(card, T::TourScore) == L"2.0");
        CHECK(field(card, T::TourScore, 1) == L"0.5");
        CHECK(resultsComparisonForRun(tour) == resultsComparisonLine(2.0, 0.5461));
        for (const auto power : {BenchmarkPower::Battery, BenchmarkPower::Unknown, BenchmarkPower::Changed}) {
            tour.power = power;
            CHECK(resultsReferenceFor(tour) != nullptr);
            CHECK(!resultsComparisonForRun(tour).empty());
        }
        tour.power = BenchmarkPower::Mains;
        constexpr std::array<T, kFilmTourSceneCount> scenes{T::TourDuskPool, T::TourSanctuary, T::TourVortex,
            T::TourShanghai, T::TourEarth, T::TourBathroom};
        const auto saved = resultsCardText(card);
        for (size_t i = 0; i < scenes.size(); ++i) {
            const auto label = std::wstring(resultText(scenes[i]));
            const auto& median = card.rows[1 + i * 2];
            const auto& worst = card.rows[2 + i * 2];
            CHECK(median.label == label + L" · " + resultText(T::Typical));
            CHECK(worst.label == label + L" · " + resultText(T::Worst));
            CHECK(median.values[0].text == std::to_wstring(i + 1) + L".0");
            CHECK(worst.values[0].text == std::to_wstring(i + 2) + L".0");
            // Both logical rows and the scene name appear in the exported text.
            CHECK(saved.find(label) != std::wstring::npos);
        }
        tour.tourMediansMs[0] = std::numeric_limits<double>::quiet_NaN();
        CHECK(resultsReferenceFor(tour) == nullptr);
        tour.outcome = ResultsOutcome::Cancelled;
        CHECK(field(makeResultsCard(viewer, tour), T::TourScore) == resultText(T::Unavailable));
    }
    {
        auto shot = s;
        shot.mode = BenchmarkMode::RenderTest;
        shot.stage = BenchmarkStage::Finished;
        shot.outcome = ResultsOutcome::Completed;
        shot.reason = BenchmarkReason::None;
        shot.width = shot.inputWidth = 1920;
        shot.height = shot.inputHeight = 1080;
        shot.tilesTotal = shot.tilesDone = 510;
        shot.samplesPerPixel = 24;
        shot.renderSeconds = 19.0;
        shot.megaSamplesPerSecond = 6.63552;
        shot.renderPathTraced = true;
        auto card = makeResultsCard(viewer, shot);
        CHECK(field(card, T::RenderTime) == L"19.0");
        CHECK(field(card, T::RenderRate) == L"6.6");
        CHECK(field(card, T::Tiles) == L"510 / 510");
        CHECK(field(card, T::SamplesPerPixel) == L"24");
        CHECK(field(card, T::RenderMode) == resultText(T::RenderPathRan));
        CHECK(field(card, T::RenderTime, 1) == L"23.3");
        CHECK(field(card, T::RenderRate, 1) == L"2.1");
        bool renderHardware = false;
        for (const auto& row : card.rows) if (row.label == L"GPU")
            renderHardware = row.values[1].text == L"NVIDIA GeForce RTX 5080 Laptop GPU";
        CHECK(renderHardware);
        CHECK(resultsComparisonForRun(shot) == resultsComparisonLine(19.0, 23.3));
        CHECK(resultsComparisonForRun(shot) == L"23% faster than the RTX 5080 reference");
        // The comparison must use wall time, not the rate or frame-time fields.
        shot.renderSeconds = 46.6;
        shot.megaSamplesPerSecond = 100.0;
        shot.medianMs = 0.1;
        CHECK(resultsComparisonForRun(shot) == L"50% slower than the RTX 5080 reference");
        const auto* reference = resultsReferenceFor(shot);
        CHECK(reference && reference->snapshot.vendorId == 0x10de && reference->snapshot.deviceId == 0x2c59);
        CHECK(reference && reference->hardware.cpu == ResultsCpuModel::IntelCoreUltra9_275HX);
        shot.renderPathTraced = false;
        card = makeResultsCard(viewer, shot);
        CHECK(field(card, T::RenderMode) == resultText(T::RenderRasterRan));
        CHECK(field(card, T::RenderTime, 1) == L"\u2014");
        CHECK(resultsComparisonForRun(shot).empty());
        shot.renderPathTraced = true;
        shot.samplesPerPixel = 23;
        CHECK(resultsReferenceFor(shot) == nullptr);
        shot.samplesPerPixel = 24;
        shot.renderSeconds = std::numeric_limits<double>::quiet_NaN();
        CHECK(resultsReferenceFor(shot) == nullptr);
        shot.renderSeconds = 46.6;
        --shot.tilesDone;
        card = makeResultsCard(viewer, shot);
        CHECK(field(card, T::RenderTime) == resultText(T::Unavailable));
        CHECK(field(card, T::RenderRate) == resultText(T::Unavailable));
    }
    const auto matchingSnapshot = s;
    const auto render = [&] { return makeResultsCard(viewer, s); };
    const auto raster = render();
    CHECK(field(raster, T::Outcome) == resultText(T::Completed));
    CHECK(field(raster, T::Typical) != resultText(T::Unavailable));
    CHECK(field(raster, T::ColdStart) == L"0.0 (this launch)");
    CHECK(field(raster, T::WarmStart) == resultText(T::NotMeasuredYet));
    CHECK(field(raster, T::ColdStart, 1) == L"36.7");
    CHECK(field(raster, T::WarmStart, 1) == L"7.4");
    CHECK(field(raster, T::Driver) == L"32.5.12.3456");
    const auto tableText = resultsCardText(raster);
    CHECK(tableText.find(L"987654321") == tableText.npos);
    bool distinctHardware = false;
    for (const auto& row : raster.rows) if (row.label == L"GPU") {
        distinctHardware = row.values[0].text == L"NVIDIA GeForce RTX 4060 Laptop GPU" &&
                         row.values[1].text == L"NVIDIA GeForce RTX 5080 Laptop GPU";
    }
    CHECK(distinctHardware);
    const auto hardwareCell = [](const ResultCard& card, std::wstring_view label, size_t column) {
        for (const auto& row : card.rows) if (row.label == label) return row.values[column].text;
        return std::wstring();
    };
    const auto cpuWork = std::wstring(L" · ") + resultText(T::Ran) + L" · " + resultText(T::Scripted);
    const auto npuOff = std::wstring(L" · ") + resultText(T::Off);
    CHECK(hardwareCell(raster,L"CPU",0) == L"Intel Core i9-13900H" + cpuWork);
    CHECK(hardwareCell(raster,L"CPU",1) == L"Intel Core Ultra 9 275HX" + cpuWork);
    CHECK(hardwareCell(raster,L"NPU",0) == resultText(T::NoNpu) + npuOff);
    CHECK(hardwareCell(raster,L"NPU",1) == L"Intel AI Boost" + npuOff);
    {
        auto unknownHost = viewer;
        unknownHost.hardware = {static_cast<ResultsCpuModel>(255), static_cast<ResultsNpuModel>(255)};
        auto earlyFailure = s;
        earlyFailure.measuredCount = 0;
        earlyFailure.outcome = ResultsOutcome::Unavailable;
        const auto unavailable = makeResultsCard(unknownHost, earlyFailure);
        CHECK(hardwareCell(unavailable,L"CPU",0) == std::wstring(resultText(T::Unknown)) + L" · " + resultText(T::Unknown));
        CHECK(hardwareCell(unavailable,L"NPU",0) == resultText(T::Unknown) + npuOff);
        CHECK(hardwareCell(unavailable,L"CPU",1) == L"—" && hardwareCell(unavailable,L"NPU",1) == L"—");
        unknownHost.hardware = {ResultsCpuModel::Intel, ResultsNpuModel::Unknown, 6, 0xba, 0x8086, 0xabcd};
        const auto publicCodes = makeResultsCard(unknownHost,earlyFailure);
        CHECK(hardwareCell(publicCodes,L"CPU",0).starts_with(L"Intel · CPUID 06:BA"));
        CHECK(hardwareCell(publicCodes,L"NPU",0).starts_with(L"Intel · PCI 8086:ABCD"));
    }
    CHECK(raster.headings[2] == resultText(T::Reference));
    CHECK(tableText.find(L"RC1") != tableText.npos);
    CHECK(field(raster, T::Typical, 1) != L"—");
    CHECK(field(raster, T::Worst, 1) != L"—");
    CHECK(field(raster,T::Samples,1) == L"180 / 180");
    CHECK(raster.rows.front().label == resultText(T::Typical));
    CHECK(raster.rows[1].label == resultText(T::Worst));
    const auto columnEnds = [&](T key) {
        const auto pos = tableText.find(resultText(key));
        auto line = tableText.substr(pos,tableText.find(L"\r\n",pos)-pos);
        return std::pair{line.rfind(L" | "),line.size()};
    };
    CHECK(columnEnds(T::Typical) == columnEnds(T::Worst));
    // In English every logical line of the fixed-pitch table must have the
    // same separator columns, even an accented letter or a spacing middle dot.
    auto punctuation = raster;
    punctuation.rows[3].values[0] = {L"Résumé · D3D12 · GPU"};
    const auto padded = resultsCardText(punctuation);
    size_t first = std::wstring::npos, second = std::wstring::npos;
    for (size_t start = 0; start < padded.size();) {
        const auto end = padded.find(L"\r\n", start);
        const auto line = padded.substr(start, end == padded.npos ? padded.npos : end-start);
        if (const auto sep = line.find(L" | "); sep != line.npos) {
            if (first == padded.npos) { first = sep; second = line.rfind(L" | "); }
            CHECK(first == sep && second == line.rfind(L" | "));
        }
        if (end == padded.npos) break;
        start = end + 2;
    }
    s.power = BenchmarkPower::Battery;
    CHECK(field(render(),T::Typical,1) == L"—");
    s = matchingSnapshot;
    s.evidence[static_cast<size_t>(BenchmarkFeature::Director)] = BenchmarkEvidence::Unknown;
    CHECK(field(render(), T::Typical, 1) == L"—");
    s = matchingSnapshot;
    --s.width;
    CHECK(field(render(),T::Worst,1) == L"—");
    s = matchingSnapshot;
    --s.measuredCount;
    CHECK(field(render(),T::Worst,1) == L"—");
    for (const auto mode : {BenchmarkMode::Raster, BenchmarkMode::PathTracing}) {
        s = matchingSnapshot;
        s.mode = mode;
        s.evidence[1] = mode == BenchmarkMode::Raster ? BenchmarkEvidence::RasterGpu : BenchmarkEvidence::PathTracingGpu;
        s.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] = BenchmarkEvidence::DlssGpu;
        const auto substituted = render();
        CHECK(field(substituted, T::Typical) == resultText(T::Unavailable));
        CHECK(field(substituted, T::Worst) == resultText(T::Unavailable));
        CHECK(field(substituted, T::Typical, 1) == L"—");
    }
    s = matchingSnapshot;
    s.mode = BenchmarkMode::PathTracing;
    CHECK(field(render(), T::Typical) == resultText(T::Unavailable));
    s.evidence[1] = BenchmarkEvidence::PathTracingGpu;
    CHECK(field(render(), T::Outcome) == resultText(T::Completed));
    CHECK(field(render(), T::Workload).find(L"PT1") != std::wstring::npos);
    CHECK(field(render(), T::Typical, 1) != L"—");
    s.mode = BenchmarkMode::DlssQuality;
    s.evidence[1] = BenchmarkEvidence::RasterGpu;
    CHECK(field(render(), T::Worst) == resultText(T::Unavailable));
    s.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] = BenchmarkEvidence::DlssGpu;
    CHECK(field(render(), T::Outcome) == resultText(T::Completed));
    CHECK(field(render(), T::Workload).find(L"DLSS-Q1") != std::wstring::npos);
    CHECK(field(render(), T::Typical, 1) == L"—");
    s.inputWidth = 853;
    s.inputHeight = 480;
    CHECK(field(render(), T::Typical, 1) != L"—");
    --s.measuredCount;
    CHECK(field(render(), T::Worst) == resultText(T::Unavailable));
    s.measuredCount = kResultsMeasuredCount;
    s.medianMs = std::numeric_limits<double>::quiet_NaN();
    CHECK(field(render(), T::Typical) == resultText(T::Unavailable));
    s.medianMs = 1.0;
    for (auto outcome : {ResultsOutcome::Cancelled, ResultsOutcome::Interrupted, ResultsOutcome::Unavailable}) {
        s.outcome = outcome;
        CHECK(field(render(), T::Typical) == resultText(T::Unavailable));
        CHECK(field(render(), T::Worst) == resultText(T::Unavailable));
    }
    viewer.startup.coldSeconds.reset();
    CHECK(field(render(), T::ColdStart) == resultText(T::NotMeasuredYet));
    {
        // Protocol 2 references (build 2.4.0.0) must match protocol-2 runs across all
        // five benchmark modes without cross-matching other protocol references,
        // while unknown protocols (0 and 5) must return nullptr and render no comparison.
        for (const auto& cfg : {std::tuple{BenchmarkMode::Raster, 1280u, 720u, L"RC2", 0.8135, 1.5665},
                                std::tuple{BenchmarkMode::PathTracing, 1280u, 720u, L"PT2", 6.9582, 9.5294},
                                std::tuple{BenchmarkMode::DlssQuality, 853u, 480u, L"DLSS-Q2", 1.1690, 2.1181}}) {
            const auto [mode, iw, ih, expectedTag, expectedMedian, expectedWorst] = cfg;
            auto p2 = matchingSnapshot;
            p2.protocol = 2u;
            p2.mode = mode;
            p2.inputWidth = iw;
            p2.inputHeight = ih;
            p2.evidence[static_cast<size_t>(BenchmarkFeature::Lighting)] =
                mode == BenchmarkMode::PathTracing ? BenchmarkEvidence::PathTracingGpu : BenchmarkEvidence::RasterGpu;
            p2.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] =
                mode == BenchmarkMode::DlssQuality ? BenchmarkEvidence::DlssGpu : BenchmarkEvidence::Off;
            const auto* p2Ref = resultsReferenceFor(p2);
            CHECK(p2Ref != nullptr);
            if (p2Ref) {
                CHECK(std::string_view(p2Ref->build) == "2.4.0.0");
                CHECK(p2Ref->snapshot.protocol == 2u);
                CHECK(p2Ref->snapshot.mode == mode);
                CHECK(p2Ref->snapshot.medianMs == expectedMedian);
                CHECK(p2Ref->snapshot.worstMs == expectedWorst);
            }
            CHECK(resultsComparisonForRun(p2) == resultsComparisonLine(p2.medianMs, expectedMedian));
            const auto p2Card = makeResultsCard(viewer, p2);
            CHECK(field(p2Card, T::Workload).find(expectedTag) != std::wstring::npos);
            CHECK(field(p2Card, T::Build, 1) == L"2.4.0.0");
            CHECK(field(p2Card, T::Driver, 1) == L"32.0.16.2147");
            CHECK(field(p2Card, T::Typical, 1) != L"\u2014");
            CHECK(p2Card.note.find(resultText(T::NoReference)) == std::wstring::npos);
            for (const uint32_t badProto : {0u, 5u}) {
                auto bad = p2;
                bad.protocol = badProto;
                CHECK(resultsReferenceFor(bad) == nullptr);
                CHECK(resultsComparisonForRun(bad).empty());
                const auto badCard = makeResultsCard(viewer, bad);
                CHECK(field(badCard, T::Typical, 1) == L"\u2014");
                CHECK(badCard.note.find(resultText(T::NoReference)) != std::wstring::npos);
            }
        }
        {
            auto tourP2 = matchingSnapshot;
            tourP2.protocol = 2u;
            tourP2.mode = BenchmarkMode::FilmTour;
            tourP2.tourFramesDone = kFilmTourSceneCount * (kFilmTourWarmupCount + kFilmTourMeasuredCount);
            tourP2.medianMs = 2.0;
            for (size_t i = 0; i < kFilmTourSceneCount; ++i) {
                tourP2.tourMediansMs[i] = double(i + 1);
                tourP2.tourWorstMs[i] = double(i + 2);
            }
            const auto* tourRef = resultsReferenceFor(tourP2);
            CHECK(tourRef != nullptr);
            if (tourRef) {
                CHECK(std::string_view(tourRef->build) == "2.4.0.0");
                CHECK(tourRef->snapshot.protocol == 2u);
                CHECK(tourRef->snapshot.medianMs == 0.7955);
            }
            CHECK(resultsComparisonForRun(tourP2) == resultsComparisonLine(2.0, 0.7955));
            const auto tourP2Card = makeResultsCard(viewer, tourP2);
            CHECK(field(tourP2Card, T::TourScore, 1) == L"0.8");
            CHECK(field(tourP2Card, T::Build, 1) == L"2.4.0.0");
            for (const uint32_t badProto : {0u, 5u}) {
                auto bad = tourP2;
                bad.protocol = badProto;
                CHECK(resultsReferenceFor(bad) == nullptr);
                CHECK(resultsComparisonForRun(bad).empty());
                CHECK(field(makeResultsCard(viewer, bad), T::TourScore, 1) == L"\u2014");
            }
        }
        {
            auto shotP2 = matchingSnapshot;
            shotP2.protocol = 2u;
            shotP2.mode = BenchmarkMode::RenderTest;
            shotP2.width = shotP2.inputWidth = 1920;
            shotP2.height = shotP2.inputHeight = 1080;
            shotP2.tilesTotal = shotP2.tilesDone = 510;
            shotP2.samplesPerPixel = 24;
            shotP2.renderSeconds = 19.0;
            shotP2.megaSamplesPerSecond = 6.63552;
            shotP2.renderPathTraced = true;
            const auto* shotRef = resultsReferenceFor(shotP2);
            CHECK(shotRef != nullptr);
            if (shotRef) {
                CHECK(std::string_view(shotRef->build) == "2.4.0.0");
                CHECK(shotRef->snapshot.protocol == 2u);
                CHECK(shotRef->snapshot.renderSeconds == 31.3780);
                CHECK(shotRef->snapshot.megaSamplesPerSecond == 1.5860);
            }
            CHECK(resultsComparisonForRun(shotP2) == resultsComparisonLine(19.0, 31.3780));
            const auto shotP2Card = makeResultsCard(viewer, shotP2);
            CHECK(field(shotP2Card, T::RenderTime, 1) == L"31.4");
            CHECK(field(shotP2Card, T::RenderRate, 1) == L"1.6");
            CHECK(field(shotP2Card, T::Build, 1) == L"2.4.0.0");
            for (const uint32_t badProto : {0u, 5u}) {
                auto bad = shotP2;
                bad.protocol = badProto;
                CHECK(resultsReferenceFor(bad) == nullptr);
                CHECK(resultsComparisonForRun(bad).empty());
                CHECK(field(makeResultsCard(viewer, bad), T::RenderTime, 1) == L"\u2014");
            }
        }
        // Protocol 3 references (build 2.4.1.0) must match protocol-3 runs across all
        // five benchmark modes without cross-matching protocol-1 or protocol-2 references.
        for (const auto& cfg : {std::tuple{BenchmarkMode::Raster, 1280u, 720u, L"RC3", 0.7304, 1.3397},
                                std::tuple{BenchmarkMode::PathTracing, 1280u, 720u, L"PT3", 5.4236, 9.6172},
                                std::tuple{BenchmarkMode::DlssQuality, 853u, 480u, L"DLSS-Q3", 1.0740, 2.0114}}) {
            const auto [mode, iw, ih, expectedTag, expectedMedian, expectedWorst] = cfg;
            auto p3 = matchingSnapshot;
            p3.protocol = 3u;
            p3.mode = mode;
            p3.inputWidth = iw;
            p3.inputHeight = ih;
            p3.evidence[static_cast<size_t>(BenchmarkFeature::Lighting)] =
                mode == BenchmarkMode::PathTracing ? BenchmarkEvidence::PathTracingGpu : BenchmarkEvidence::RasterGpu;
            p3.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] =
                mode == BenchmarkMode::DlssQuality ? BenchmarkEvidence::DlssGpu : BenchmarkEvidence::Off;
            const auto* p3Ref = resultsReferenceFor(p3);
            CHECK(p3Ref != nullptr);
            if (p3Ref) {
                CHECK(std::string_view(p3Ref->build) == "2.4.1.0");
                CHECK(p3Ref->snapshot.protocol == 3u);
                CHECK(p3Ref->snapshot.mode == mode);
                CHECK(p3Ref->snapshot.medianMs == expectedMedian);
                CHECK(p3Ref->snapshot.worstMs == expectedWorst);
            }
            CHECK(resultsComparisonForRun(p3) == resultsComparisonLine(p3.medianMs, expectedMedian));
            const auto p3Card = makeResultsCard(viewer, p3);
            CHECK(field(p3Card, T::Workload).find(expectedTag) != std::wstring::npos);
            CHECK(field(p3Card, T::Build, 1) == L"2.4.1.0");
            CHECK(field(p3Card, T::Driver, 1) == L"32.0.16.2147");
            CHECK(field(p3Card, T::Typical, 1) != L"\u2014");
            CHECK(p3Card.note.find(resultText(T::NoReference)) == std::wstring::npos);
        }
        {
            auto tourP3 = matchingSnapshot;
            tourP3.protocol = 3u;
            tourP3.mode = BenchmarkMode::FilmTour;
            tourP3.tourFramesDone = kFilmTourSceneCount * (kFilmTourWarmupCount + kFilmTourMeasuredCount);
            tourP3.medianMs = 2.0;
            for (size_t i = 0; i < kFilmTourSceneCount; ++i) {
                tourP3.tourMediansMs[i] = double(i + 1);
                tourP3.tourWorstMs[i] = double(i + 2);
            }
            const auto* tourRef = resultsReferenceFor(tourP3);
            CHECK(tourRef != nullptr);
            if (tourRef) {
                CHECK(std::string_view(tourRef->build) == "2.4.1.0");
                CHECK(tourRef->snapshot.protocol == 3u);
                CHECK(tourRef->snapshot.medianMs == 0.7424);
            }
            CHECK(resultsComparisonForRun(tourP3) == resultsComparisonLine(2.0, 0.7424));
            const auto tourP3Card = makeResultsCard(viewer, tourP3);
            CHECK(field(tourP3Card, T::TourScore, 1) == L"0.7");
            CHECK(field(tourP3Card, T::Build, 1) == L"2.4.1.0");
        }
        {
            auto shotP3 = matchingSnapshot;
            shotP3.protocol = 3u;
            shotP3.mode = BenchmarkMode::RenderTest;
            shotP3.width = shotP3.inputWidth = 1920;
            shotP3.height = shotP3.inputHeight = 1080;
            shotP3.tilesTotal = shotP3.tilesDone = 510;
            shotP3.samplesPerPixel = 24;
            shotP3.renderSeconds = 19.0;
            shotP3.megaSamplesPerSecond = 6.63552;
            shotP3.renderPathTraced = true;
            const auto* shotRef = resultsReferenceFor(shotP3);
            CHECK(shotRef != nullptr);
            if (shotRef) {
                CHECK(std::string_view(shotRef->build) == "2.4.1.0");
                CHECK(shotRef->snapshot.protocol == 3u);
                CHECK(shotRef->snapshot.renderSeconds == 31.2178);
                CHECK(shotRef->snapshot.megaSamplesPerSecond == 1.5942);
            }
            CHECK(resultsComparisonForRun(shotP3) == resultsComparisonLine(19.0, 31.2178));
            const auto shotP3Card = makeResultsCard(viewer, shotP3);
            CHECK(field(shotP3Card, T::RenderTime, 1) == L"31.2");
            CHECK(field(shotP3Card, T::RenderRate, 1) == L"1.6");
            CHECK(field(shotP3Card, T::Build, 1) == L"2.4.1.0");
        }
        // Protocol 4 references (build 2.4.2.0): fixed-shot modes (below), Film tour, and
        // Render test must match protocol-4 runs without cross-matching Protocols 1-3.
        for (const auto& cfg : {std::tuple{BenchmarkMode::Raster, 1280u, 720u, L"RC4", 0.7552, 0.7848},
                                std::tuple{BenchmarkMode::PathTracing, 1280u, 720u, L"PT4", 6.8709, 10.3137},
                                std::tuple{BenchmarkMode::DlssQuality, 853u, 480u, L"DLSS-Q4", 1.3811, 2.1685}}) {
            const auto [mode, iw, ih, expectedTag, expectedMedian, expectedWorst] = cfg;
            auto p4 = matchingSnapshot;
            p4.protocol = 4u;
            p4.mode = mode;
            p4.inputWidth = iw;
            p4.inputHeight = ih;
            p4.evidence[static_cast<size_t>(BenchmarkFeature::Lighting)] =
                mode == BenchmarkMode::PathTracing ? BenchmarkEvidence::PathTracingGpu : BenchmarkEvidence::RasterGpu;
            p4.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] =
                mode == BenchmarkMode::DlssQuality ? BenchmarkEvidence::DlssGpu : BenchmarkEvidence::Off;
            const auto* p4Ref = resultsReferenceFor(p4);
            CHECK(p4Ref != nullptr);
            if (p4Ref) {
                CHECK(std::string_view(p4Ref->build) == "2.4.2.0");
                CHECK(p4Ref->snapshot.protocol == 4u);
                CHECK(p4Ref->snapshot.mode == mode);
                CHECK(p4Ref->snapshot.medianMs == expectedMedian);
                CHECK(p4Ref->snapshot.worstMs == expectedWorst);
            }
            CHECK(resultsComparisonForRun(p4) == resultsComparisonLine(p4.medianMs, expectedMedian));
            const auto p4Card = makeResultsCard(viewer, p4);
            CHECK(field(p4Card, T::Workload).find(expectedTag) != std::wstring::npos);
            CHECK(field(p4Card, T::Build, 1) == L"2.4.2.0");
            CHECK(field(p4Card, T::Driver, 1) == L"32.0.16.2147");
            CHECK(field(p4Card, T::Typical, 1) != L"\u2014");
            CHECK(p4Card.note.find(resultText(T::NoReference)) == std::wstring::npos);
        }
        {
            auto tourP4 = matchingSnapshot;
            tourP4.protocol = 4u;
            tourP4.mode = BenchmarkMode::FilmTour;
            tourP4.tourFramesDone = kFilmTourSceneCount * (kFilmTourWarmupCount + kFilmTourMeasuredCount);
            tourP4.medianMs = 2.0;
            for (size_t i = 0; i < kFilmTourSceneCount; ++i) {
                tourP4.tourMediansMs[i] = double(i + 1);
                tourP4.tourWorstMs[i] = double(i + 2);
            }
            const auto* tourRef = resultsReferenceFor(tourP4);
            CHECK(tourRef != nullptr);
            if (tourRef) {
                CHECK(std::string_view(tourRef->build) == "2.4.2.0");
                CHECK(tourRef->snapshot.protocol == 4u);
                CHECK(tourRef->snapshot.medianMs == 0.7474);
            }
            CHECK(resultsComparisonForRun(tourP4) == resultsComparisonLine(2.0, 0.7474));
            const auto tourP4Card = makeResultsCard(viewer, tourP4);
            CHECK(field(tourP4Card, T::TourScore, 1) == L"0.7");
            CHECK(field(tourP4Card, T::Build, 1) == L"2.4.2.0");
        }
        {
            auto shotP4 = matchingSnapshot;
            shotP4.protocol = 4u;
            shotP4.mode = BenchmarkMode::RenderTest;
            shotP4.width = shotP4.inputWidth = 1920;
            shotP4.height = shotP4.inputHeight = 1080;
            shotP4.tilesTotal = shotP4.tilesDone = 510;
            shotP4.samplesPerPixel = 24;
            shotP4.renderSeconds = 19.0;
            shotP4.megaSamplesPerSecond = 6.63552;
            shotP4.renderPathTraced = true;
            const auto* shotRef = resultsReferenceFor(shotP4);
            CHECK(shotRef != nullptr);
            if (shotRef) {
                CHECK(std::string_view(shotRef->build) == "2.4.2.0");
                CHECK(shotRef->snapshot.protocol == 4u);
                CHECK(shotRef->snapshot.renderSeconds == 32.5016);
                CHECK(shotRef->snapshot.megaSamplesPerSecond == 1.5312);
            }
            CHECK(resultsComparisonForRun(shotP4) == resultsComparisonLine(19.0, 32.5016));
            const auto shotP4Card = makeResultsCard(viewer, shotP4);
            CHECK(field(shotP4Card, T::RenderTime, 1) == L"32.5");
            CHECK(field(shotP4Card, T::RenderRate, 1) == L"1.5");
            CHECK(field(shotP4Card, T::Build, 1) == L"2.4.2.0");
        }
        // Exact-value path-tracing benchmark guard must pass on opening flags (with or without bit 21)
        // and throw BenchmarkWorkloadChanged if any of interFlags bits 23..26 is set.
        {
            auto guardThrew = [](uint32_t interFlags) {
                try {
                    checkPathTracingBenchmarkWorkload(true, 8.0f, 2u, 1u, 65u, 0u, interFlags, 0u);
                    return false;
                } catch (const BenchmarkWorkloadChanged&) {
                    return true;
                }
            };
            CHECK(!guardThrew(kPathTracingBenchmarkOpeningInterFlags));
            CHECK(!guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 21u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 23u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 24u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 25u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 26u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 27u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 28u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 29u)));
            CHECK(guardThrew(kPathTracingBenchmarkOpeningInterFlags | (1u << 30u)));
            // Phase 4 (#11): PSDeterministicResolve firefly clamp must be 0 under benchmark, accumulate, or rollback.
            CHECK(deterministicResolveFlags(false, false, false) == 1u);
            CHECK(deterministicResolveFlags(true,  false, false) == 0u);
            CHECK(deterministicResolveFlags(false, true,  false) == 0u);
            CHECK(deterministicResolveFlags(false, false, true)  == 0u);
            CHECK(deterministicResolveFlags(false, true,  true)  == 0u);
        }
        // #15a: Dynamic 1440p Workload formatting, target-size fallback, request validation, and reference non-match.
        {
            BenchmarkRequest req{};
            CHECK(isValidBenchmarkRequest(req));
            req.mode = BenchmarkMode::DlssQuality;
            req.targetWidth = 2560; req.targetHeight = 1440; req.rayReconstruction = true;
            CHECK(isValidBenchmarkRequest(req));
            req.targetWidth = 0; req.targetHeight = 0;
            CHECK(!isValidBenchmarkRequest(req)); // RR disallowed at 720p
            req.targetWidth = 2560; req.targetHeight = 1440; req.mode = BenchmarkMode::Raster;
            CHECK(!isValidBenchmarkRequest(req)); // RR disallowed on Raster
            req.rayReconstruction = false;
            CHECK(isValidBenchmarkRequest(req));
            req.mode = BenchmarkMode::FilmTour;
            CHECK(!isValidBenchmarkRequest(req)); // 1440p disallowed on FilmTour
            req.mode = BenchmarkMode::RenderTest;
            CHECK(!isValidBenchmarkRequest(req)); // explicit target disallowed on RenderTest
            req.mode = BenchmarkMode::Raster; req.targetWidth = 1920; req.targetHeight = 1080;
            CHECK(!isValidBenchmarkRequest(req)); // arbitrary non-1440p size disallowed

            auto qhd = s;
            qhd.protocol = 2u;
            qhd.mode = BenchmarkMode::DlssQuality;
            qhd.width = 2560; qhd.height = 1440;
            qhd.targetWidth = 2560; qhd.targetHeight = 1440;
            qhd.inputWidth = 1707; qhd.inputHeight = 960;
            qhd.rayReconstruction = true;
            qhd.evidence[static_cast<size_t>(BenchmarkFeature::Lighting)] = BenchmarkEvidence::PathTracingGpu;
            qhd.evidence[static_cast<size_t>(BenchmarkFeature::Upscaling)] = BenchmarkEvidence::DlssGpu;
            CHECK(resultsReferenceFor(qhd) == nullptr);
            const auto qhdCard = makeResultsCard(viewer, qhd);
            const auto wl = field(qhdCard, T::Workload);
            CHECK(wl.find(L"DLSS-RR2") != std::wstring::npos);
            CHECK(wl.find(L"2560 × 1440") != std::wstring::npos);
            CHECK(wl.find(L"1280 × 720") == std::wstring::npos);

            // Failed 1440p run with 0x0 measured canvas still preserves target 2560 x 1440 in Workload row.
            auto failedQhd = qhd;
            failedQhd.width = 0; failedQhd.height = 0;
            failedQhd.outcome = ResultsOutcome::Unavailable;
            const auto failedWl = field(makeResultsCard(viewer, failedQhd), T::Workload);
            CHECK(failedWl.find(L"2560 × 1440") != std::wstring::npos);

            // Failed 720p run with 0x0 canvas and 0x0 target falls back to 1280 x 720.
            auto zeroDefault = s;
            zeroDefault.width = 0; zeroDefault.height = 0;
            zeroDefault.targetWidth = 0; zeroDefault.targetHeight = 0;
            CHECK(field(makeResultsCard(viewer, zeroDefault), T::Workload).find(L"1280 × 720") != std::wstring::npos);

            // RTL (ar-SA) formats 2560 x 1440 with LRO bidi wrap.
            auto& strings = UiStrings::instance();
            CHECK(strings.load("assets/strings", "ar-SA"));
            const auto rtlWl = field(makeResultsCard(viewer, qhd), T::Workload);
            CHECK(rtlWl.find(L"\u202d2560 × 1440\u202c") != std::wstring::npos);
            strings.clear();
        }
    }
    {
        auto withPsdb = viewer;
        withPsdb.startup.shaderCacheKnown = true;
        withPsdb.startup.psdbHits = 62;
        withPsdb.startup.startupPipelines = 69;
        const auto card = makeResultsCard(withPsdb, matchingSnapshot);
        CHECK(hardwareCell(card, L"PSDB", 0) == std::wstring(resultText(T::Ran)) + L" \u00b7 62 / 69");
        CHECK(hardwareCell(card, L"PSDB", 1) == L"\u2014");

        withPsdb.startup.psdbHits = 0;
        const auto fallbackCard = makeResultsCard(withPsdb, matchingSnapshot);
        CHECK(hardwareCell(fallbackCard, L"PSDB", 0) == std::wstring(resultText(T::Fallback)) + L" \u00b7 0 / 69");
    }
    if (SUCCEEDED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) {
        // Every localized report, including its numeric padding and UTF-8
        // glyphs, fits within the original privacy/export size limit.
        auto& strings = UiStrings::instance();
        for (const auto& lang : uiAvailableLanguages("assets/strings")) {
            CHECK(strings.load("assets/strings",lang));
            for (const uint32_t hits : {62u, 0u}) {
                auto langViewer = viewer;
                langViewer.startup.shaderCacheKnown = true;
                langViewer.startup.psdbHits = hits;
                langViewer.startup.startupPipelines = 69;
                const auto card = makeResultsCard(langViewer, matchingSnapshot);
                const auto text = resultsCardText(card);
                const auto bytes = WideCharToMultiByte(CP_UTF8,0,text.data(),static_cast<int>(text.size()),nullptr,0,nullptr,nullptr);
                CHECK(bytes > 0 && bytes <= 8192);
                if (lang == "ar-SA") {
                    const std::wstring expectedFrac = hits > 0 ? L"\u202d62 / 69\u202c" : L"\u202d0 / 69\u202c";
                    CHECK(hardwareCell(card, L"PSDB", 0).find(expectedFrac) != std::wstring::npos);
                }
            }
        }
        strings.clear();
        singleSaveTests(viewer, matchingSnapshot);
        RenderTestImage image;
        image.width = 1280; image.height = 720;
        image.rgba.resize(size_t(image.width) * image.height * 4, 255);
        CHECK(image.valid());
        image.rgba[0] = 0x12; image.rgba[1] = 0x34; image.rgba[2] = 0x56;
        image.rgba.pop_back();
        CHECK(!image.valid());
        image.rgba.push_back(255);
        CHECK(!validRenderTestImageSize(1281, 720, image.rgba.size()));
        CHECK(!validRenderTestImageSize(1920, 1080, image.rgba.size()));
        const auto picture = fs::temp_directory_path() / L"boo-render-image-test.png";
        const auto card = makeResultsCard(viewer, matchingSnapshot);
        CHECK(writeResultsFile(picture, card, L"en-US", false, ResultsSaveKind::Picture, &image));
        Microsoft::WRL::ComPtr<IWICImagingFactory> wic;
        Microsoft::WRL::ComPtr<IWICBitmapDecoder> decoder;
        Microsoft::WRL::ComPtr<IWICBitmapFrameDecode> frame;
        CHECK(SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic))));
        if (wic) CHECK(SUCCEEDED(wic->CreateDecoderFromFilename(picture.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnLoad, &decoder)));
        if (decoder) CHECK(SUCCEEDED(decoder->GetFrame(0, &frame)));
        UINT w{}, h{};
        CHECK(frame && SUCCEEDED(frame->GetSize(&w, &h)) && w == image.width && h == image.height);
        Microsoft::WRL::ComPtr<IWICFormatConverter> converted;
        if (wic) CHECK(SUCCEEDED(wic->CreateFormatConverter(&converted)));
        if (converted && frame) CHECK(SUCCEEDED(converted->Initialize(frame.Get(), GUID_WICPixelFormat32bppRGBA,
            WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom)));
        BYTE firstPixel[4]{}; WICRect pixel{0, 0, 1, 1};
        CHECK(converted && SUCCEEDED(converted->CopyPixels(&pixel, 4, 4, firstPixel)) &&
              firstPixel[0] == 0x12 && firstPixel[1] == 0x34 && firstPixel[2] == 0x56 && firstPixel[3] == 255);
        image.rgba.pop_back();
        CHECK(!writeResultsFile(picture, card, L"en-US", false, ResultsSaveKind::Picture, &image));
        converted.Reset(); frame.Reset(); decoder.Reset(); wic.Reset();
        fs::remove(picture);
        CoUninitialize();
    } else CHECK(false);
    return failures ? 1 : 0;
}
