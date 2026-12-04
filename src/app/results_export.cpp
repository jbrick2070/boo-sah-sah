#include "boo/results_export.hpp"
#include "boo/results_card.hpp"
#include "boo/render_test_image.hpp"
#include "results_export_transaction.hpp"

#include <windows.h>
#include <d2d1.h>
#include <dwrite.h>
#include <shobjidl.h>
#include <shlobj.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

namespace boo {
namespace {
using Microsoft::WRL::ComPtr;
using Path = std::filesystem::path;
constexpr int kMaxTextBytes = 8192;
constexpr UINT kWidth = 1280, kMargin = 44;

struct Handle {
    HANDLE value;
    ~Handle() { if (value != INVALID_HANDLE_VALUE) CloseHandle(value); }
};

bool encodeCard(const ResultCard& card, std::wstring_view language, bool rtl, std::vector<BYTE>& png, UINT& height) {
    ComPtr<IDWriteFactory> text;
    ComPtr<ID2D1Factory> d2d;
    ComPtr<IWICImagingFactory> wic;
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
        reinterpret_cast<IUnknown**>(text.GetAddressOf()))) ||
        FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d.GetAddressOf())) ||
        FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic)))) return false;
    const std::wstring locale(language);
    struct Cell { ComPtr<IDWriteTextLayout> layout; D2D1_POINT_2F origin; };
    struct Band { float top, bottom; };
    std::vector<Cell> cells;
    std::vector<Band> bands;
    std::vector<float> rules;
    constexpr float full = kWidth - 2.0f*kMargin;
    constexpr std::array<float,3> widths{378, 407, full-378-407};
    constexpr float inset = 12;
    float y = kMargin;
    auto add = [&](std::wstring_view value, float x, float top, float width, float em,
                   bool bold, bool numeric, bool right, float& measuredHeight) {
        ComPtr<IDWriteTextFormat> format;
        ComPtr<IDWriteTextLayout> layout;
        // Consolas has equal advances for all ten digits. Each numeric cell is
        // positioned against the same column edge at its one-decimal precision.
        const auto family = numeric ? L"Consolas" : L"Segoe UI";
        if (FAILED(text->CreateTextFormat(family, nullptr, bold ? DWRITE_FONT_WEIGHT_SEMI_BOLD : DWRITE_FONT_WEIGHT_NORMAL,
                DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, em, locale.c_str(), &format))) return false;
        const bool readRtl = rtl && !numeric;
        if (FAILED(format->SetReadingDirection(readRtl ? DWRITE_READING_DIRECTION_RIGHT_TO_LEFT : DWRITE_READING_DIRECTION_LEFT_TO_RIGHT)) ||
            FAILED(format->SetTextAlignment(right == readRtl ? DWRITE_TEXT_ALIGNMENT_LEADING : DWRITE_TEXT_ALIGNMENT_TRAILING)) ||
            FAILED(text->CreateTextLayout(value.data(), static_cast<UINT32>(value.size()), format.Get(), width, 8192, &layout))) return false;
        DWRITE_TEXT_METRICS metrics{};
        if (FAILED(layout->GetMetrics(&metrics)) || metrics.height > 4096) return false;
        measuredHeight = (std::max)(measuredHeight, metrics.height);
        cells.push_back({std::move(layout), D2D1::Point2F(x,top)});
        return true;
    };
    auto paragraph = [&](const std::wstring& value, float size, bool bold, float gap) {
        float h = 0;
        if (!add(value, kMargin, y, full, size, bold, false, rtl, h)) return false;
        y += h + gap;
        return true;
    };
    if (!paragraph(card.title,32,true,3) || !paragraph(card.subtitle,19,false,20)) return false;
    const auto tableRow = [&](const std::array<std::wstring,3>& value, const std::array<bool,3>& numeric,
                              bool header, bool metric) {
        float height = 0, offset = 0;
        for (size_t i = 0; i < 3; ++i) {
            const float left = rtl ? kMargin + full - offset - widths[i] : kMargin + offset;
            const bool right = numeric[i] || rtl || (header && i != 0);
            if (!add(value[i], left+inset, y+7, widths[i]-2*inset, metric ? 23.0f : 20.0f,
                    header || i == 0 || metric, numeric[i], right, height)) return false;
            offset += widths[i];
        }
        const float top = y;
        y += std::ceil(height) + 14;
        if (header || metric) bands.push_back({top,y});
        rules.push_back(y);
        return true;
    };
    if (!tableRow(card.headings, {false,false,false}, true, false)) return false;
    for (size_t i = 0; i < card.rows.size(); ++i) {
        const auto& row = card.rows[i];
        if (!tableRow({row.label,row.values[0].text,row.values[1].text},
                {false,row.values[0].numeric,row.values[1].numeric}, false, i < 2)) return false;
    }
    y += 16;
    if (!paragraph(card.note,19,false,0) || y > 7800) return false;
    height = static_cast<UINT>(std::ceil(y)) + kMargin;
    ComPtr<IWICBitmap> bitmap;
    ComPtr<ID2D1RenderTarget> target;
    ComPtr<ID2D1SolidColorBrush> ink;
    const auto properties = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96);
    if (FAILED(wic->CreateBitmap(kWidth, height, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnLoad, &bitmap)) ||
        FAILED(d2d->CreateWicBitmapRenderTarget(bitmap.Get(), properties, &target)) ||
        FAILED(target->CreateSolidColorBrush(D2D1::ColorF(0x18262a), &ink))) return false;
    target->BeginDraw();
    target->Clear(D2D1::ColorF(0xf9faf7));
    target->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    for (size_t i = 0; i < bands.size(); ++i) {
        ink->SetColor(D2D1::ColorF(i ? 0xeaf4ee : 0xd4e6dc));
        target->FillRectangle(D2D1::RectF(kMargin,bands[i].top,kWidth-kMargin,bands[i].bottom),ink.Get());
    }
    ink->SetColor(D2D1::ColorF(0xd2dcd7));
    for (const float bottom : rules) target->DrawLine(D2D1::Point2F(kMargin,bottom),D2D1::Point2F(kWidth-kMargin,bottom),ink.Get());
    ink->SetColor(D2D1::ColorF(0x18262a));
    for (const auto& cell : cells) target->DrawTextLayout(cell.origin,cell.layout.Get(),ink.Get());
    ink->SetColor(D2D1::ColorF(0x18705c));
    target->FillRectangle(D2D1::RectF(0, 0, kWidth, 7), ink.Get());
    if (FAILED(target->EndDraw())) return false;
    ComPtr<IStream> stream;
    ComPtr<IWICBitmapEncoder> encoder;
    ComPtr<IWICBitmapFrameEncode> frame;
    WICPixelFormatGUID pf = GUID_WICPixelFormat24bppBGR;
    if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
        FAILED(wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) ||
        FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
        FAILED(encoder->CreateNewFrame(&frame, nullptr)) || FAILED(frame->Initialize(nullptr)) ||
        FAILED(frame->SetSize(kWidth, height)) || FAILED(frame->SetPixelFormat(&pf)) ||
        !IsEqualGUID(pf, GUID_WICPixelFormat24bppBGR) || FAILED(frame->WriteSource(bitmap.Get(), nullptr)) ||
        FAILED(frame->Commit()) || FAILED(encoder->Commit())) return false;

    // Keep only critical PNG chunks. In particular, WIC can add a resolution
    // chunk automatically. The exported file has no text, EXIF or timestamps.
    STATSTG stat{};
    if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) || stat.cbSize.QuadPart > 32ULL*1024*1024 ||
        stat.cbSize.QuadPart < 33 || FAILED(stream->Seek({}, STREAM_SEEK_SET, nullptr))) return false;
    std::vector<BYTE> source(stat.cbSize.LowPart);
    ULONG got{};
    if (FAILED(stream->Read(source.data(), stat.cbSize.LowPart, &got)) || got != source.size()) return false;
    png.assign(source.begin(), source.begin()+8);
    bool header = false, data = false, end = false;
    for (size_t pos = 8; pos < source.size();) {
        if (source.size()-pos < 12 || end) return false;
        const auto* p = source.data()+pos;
        const size_t length = (size_t(p[0]) << 24) | (size_t(p[1]) << 16) | (size_t(p[2]) << 8) | p[3];
        if (length > source.size()-pos-12) return false;
        const auto next = pos+length+12;
        const std::string_view type(reinterpret_cast<const char*>(p+4), 4);
        if (type == "IHDR" || type == "IDAT" || type == "IEND") {
            header |= type == "IHDR";
            data |= type == "IDAT";
            end = type == "IEND";
            png.insert(png.end(), source.data()+pos, source.data()+next);
        }
        pos = next;
    }
    return header && data && end;
}

bool encodeRenderImage(const RenderTestImage& image, std::vector<BYTE>& png) {
    if (!image.valid()) return false;
    ComPtr<IWICImagingFactory> wic;
    ComPtr<IStream> stream;
    ComPtr<IWICBitmapEncoder> encoder;
    ComPtr<IWICBitmapFrameEncode> frame;
    // The native PNG encoder accepts BGRA, while the renderer returns RGBA.
    std::vector<BYTE> bgra = image.rgba;
    for (size_t i = 0; i < bgra.size(); i += 4) std::swap(bgra[i], bgra[i+2]);
    WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic))) ||
        FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
        FAILED(wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) ||
        FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
        FAILED(encoder->CreateNewFrame(&frame, nullptr)) || FAILED(frame->Initialize(nullptr)) ||
        FAILED(frame->SetSize(image.width, image.height)) || FAILED(frame->SetPixelFormat(&format)) ||
        !IsEqualGUID(format, GUID_WICPixelFormat32bppBGRA) ||
        FAILED(frame->WritePixels(image.height, image.width * 4, static_cast<UINT>(bgra.size()), bgra.data())) ||
        FAILED(frame->Commit()) || FAILED(encoder->Commit())) return false;
    STATSTG stat{};
    if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) || stat.cbSize.QuadPart < 33 ||
        stat.cbSize.QuadPart > 32ULL * 1024 * 1024 || FAILED(stream->Seek({}, STREAM_SEEK_SET, nullptr))) return false;
    png.resize(stat.cbSize.LowPart);
    ULONG read{};
    return SUCCEEDED(stream->Read(png.data(), static_cast<ULONG>(png.size()), &read)) && read == png.size();
}

bool writeAndVerify(const Path& file, const void* data, DWORD size) {
    Handle handle{CreateFileW(file.c_str(), GENERIC_READ|GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr)};
    if (handle.value == INVALID_HANDLE_VALUE) return false;
    DWORD n{};
    if (!WriteFile(handle.value, data, size, &n, nullptr) || n != size ||
        !FlushFileBuffers(handle.value) || !SetFilePointerEx(handle.value, {}, nullptr, FILE_BEGIN)) return false;
    BYTE buffer[16384];
    const auto* source = static_cast<const BYTE*>(data);
    for (DWORD offset = 0; offset < size; offset += n) {
        const DWORD chunk = (std::min)(size - offset, static_cast<DWORD>(sizeof(buffer)));
        if (!ReadFile(handle.value, buffer, chunk, &n, nullptr) || n != chunk || std::memcmp(buffer, source+offset, n)) return false;
    }
    return true;
}

struct Staging {
    Path file;
    bool active = true;
    ~Staging() { if (active) DeleteFileW(file.c_str()); }
};
} // namespace

bool detail::publishResultsFile(const Path& destination, const std::function<bool(const Path&)>& stage) {
    if (!destination.is_absolute() || destination.filename().empty()) return false;
    GUID guid{};
    wchar_t id[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, id, 40)) return false;
    Staging staged{destination.parent_path() / (std::wstring(L".BOO-SAH-SAH-") + id + L".tmp")};
    if (!stage(staged.file)) return false;
    if (!MoveFileExW(staged.file.c_str(), destination.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        return false;
    staged.active = false;
    return true;
}

bool writeResultsFile(const Path& file, const ResultCard& card, std::wstring_view language, bool rtl,
                      ResultsSaveKind kind, const RenderTestImage* image) {
    if (card.rows.empty()) return false;
    if (kind == ResultsSaveKind::Text) {
        const std::wstring content = resultsCardText(card);
        if (content.empty() || content.size() > kMaxTextBytes) return false;
        const int length = static_cast<int>(content.size());
        const int bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, content.data(), length, nullptr, 0, nullptr, nullptr);
        if (bytes <= 0 || bytes > kMaxTextBytes) return false;
        std::string utf8(bytes, '\0');
        if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, content.data(), length, utf8.data(), bytes, nullptr, nullptr) != bytes) return false;
        return detail::publishResultsFile(file, [&](const Path& stage) {
            return writeAndVerify(stage, utf8.data(), static_cast<DWORD>(utf8.size()));
        });
    }
    std::vector<BYTE> png;
    UINT height{};
    if (image ? !encodeRenderImage(*image, png) : !encodeCard(card, language, rtl, png, height)) return false;
    return detail::publishResultsFile(file, [&](const Path& stage) {
        return writeAndVerify(stage, png.data(), static_cast<DWORD>(png.size()));
    });
}

std::filesystem::path writeUniqueResultsFileInDirectory(
    const std::filesystem::path& directory, const ResultCard& card,
    std::wstring_view language, bool rtl, ResultsSaveKind kind, BenchmarkMode mode,
    const RenderTestImage* image) {
    if (card.rows.empty() || !directory.is_absolute()) return {};
    std::error_code ec;
    std::filesystem::create_directories(directory, ec);
    if (ec) return {};

    // Prepare payload bytes once in memory before staging.
    std::vector<BYTE> payload;
    if (kind == ResultsSaveKind::Text) {
        const std::wstring content = resultsCardText(card);
        if (content.empty() || content.size() > kMaxTextBytes) return {};
        const int length = static_cast<int>(content.size());
        const int bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, content.data(), length, nullptr, 0, nullptr, nullptr);
        if (bytes <= 0 || bytes > kMaxTextBytes) return {};
        payload.resize(static_cast<size_t>(bytes));
        if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, content.data(), length,
                                reinterpret_cast<char*>(payload.data()), bytes, nullptr, nullptr) != bytes) {
            return {};
        }
    } else {
        UINT height{};
        if (image ? !encodeRenderImage(*image, payload) : !encodeCard(card, language, rtl, payload, height)) {
            return {};
        }
    }

    GUID guid{};
    wchar_t id[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, id, 40)) return {};
    Staging staged{directory / (std::wstring(L".BOO-SAH-SAH-") + id + L".tmp")};
    if (!writeAndVerify(staged.file, payload.data(), static_cast<DWORD>(payload.size()))) return {};

    SYSTEMTIME today{};
    GetLocalTime(&today);
    wchar_t date[16]{};
    swprintf_s(date, L"%04u-%02u-%02u", today.wYear, today.wMonth, today.wDay);
    const wchar_t* modeName = mode == BenchmarkMode::PathTracing ? L"Path tracing" :
                              mode == BenchmarkMode::DlssQuality ? L"DLSS Quality" :
                              mode == BenchmarkMode::RenderTest ? L"Render test" :
                              mode == BenchmarkMode::FilmTour ? L"Film tour" : L"Raster";
    const bool picture = kind == ResultsSaveKind::Picture;
    const std::wstring stem = std::wstring(L"BOO SAH SAH benchmark ") + date + L" " + modeName;
    const std::wstring ext = picture ? L".png" : L".txt";

    // Atomic non-overwriting publish: MoveFileExW WITHOUT MOVEFILE_REPLACE_EXISTING fails
    // with ERROR_ALREADY_EXISTS if a concurrent writer created the target name first.
    auto tryPublish = [&](const Path& target) -> bool {
        if (MoveFileExW(staged.file.c_str(), target.c_str(), MOVEFILE_WRITE_THROUGH)) {
            staged.active = false;
            return true;
        }
        return false;
    };

    Path candidate = directory / (stem + ext);
    if (tryPublish(candidate)) return candidate;
    if (GetLastError() != ERROR_ALREADY_EXISTS && GetLastError() != ERROR_FILE_EXISTS) return {};

    for (int suffix = 2; suffix <= 999; ++suffix) {
        candidate = directory / (stem + L" (" + std::to_wstring(suffix) + L")" + ext);
        if (tryPublish(candidate)) return candidate;
        const DWORD err = GetLastError();
        if (err != ERROR_ALREADY_EXISTS && err != ERROR_FILE_EXISTS) return {};
    }

    // Exhausted numeric suffixes: publish under a guaranteed unique GUID suffix, still without replacement.
    candidate = directory / (stem + L" " + id + ext);
    if (tryPublish(candidate)) return candidate;
    return {};
}

std::filesystem::path writeUniqueResultsFile(
    const ResultCard& card, std::wstring_view language, bool rtl,
    ResultsSaveKind kind, BenchmarkMode mode, const RenderTestImage* image) {
    Path dir;
    PWSTR picturesRaw = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Pictures, KF_FLAG_CREATE, nullptr, &picturesRaw)) && picturesRaw) {
        dir = Path(picturesRaw) / L"BOO SAH SAH" / L"Results";
        CoTaskMemFree(picturesRaw);
    } else {
        std::error_code ec;
        dir = std::filesystem::temp_directory_path(ec) / L"BOO SAH SAH" / L"Results";
    }
    return writeUniqueResultsFileInDirectory(dir, card, language, rtl, kind, mode, image);
}

ResultsSaveStatus pickAndSaveResults(HWND owner, const ResultCard& card, const std::wstring& language,
                                    bool rtl, const std::wstring& title, ResultsSaveKind kind, BenchmarkMode mode, const RenderTestImage* image) {
    ComPtr<IFileSaveDialog> picker;
    if (FAILED(CoCreateInstance(CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&picker))))
        return ResultsSaveStatus::Failed;
    FILEOPENDIALOGOPTIONS options{};
    if (FAILED(picker->GetOptions(&options)) || FAILED(picker->SetOptions(options | FOS_OVERWRITEPROMPT |
        FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_DONTADDTORECENT | FOS_NOCHANGEDIR))) return ResultsSaveStatus::Failed;
    const bool picture = kind == ResultsSaveKind::Picture;
    const COMDLG_FILTERSPEC filter[] = {{picture ? L"PNG image" : L"Text file", picture ? L"*.png" : L"*.txt"}};
    SYSTEMTIME today{};
    GetLocalTime(&today);
    wchar_t date[16]{};
    swprintf_s(date, L"%04u-%02u-%02u", today.wYear, today.wMonth, today.wDay);
    const wchar_t* modeName = mode == BenchmarkMode::PathTracing ? L"Path tracing" :
                              mode == BenchmarkMode::DlssQuality ? L"DLSS Quality" :
                              mode == BenchmarkMode::RenderTest ? L"Render test" :
                              mode == BenchmarkMode::FilmTour ? L"Film tour" : L"Raster";
    const std::wstring suggested = std::wstring(L"BOO SAH SAH benchmark ") + date + L" " + modeName +
                                   (picture ? L".png" : L".txt");
    if (FAILED(picker->SetTitle(title.c_str())) || FAILED(picker->SetFileTypes(1, filter)) ||
        FAILED(picker->SetDefaultExtension(picture ? L"png" : L"txt")) || FAILED(picker->SetFileName(suggested.c_str())))
        return ResultsSaveStatus::Failed;
    ComPtr<IShellItem> pictures;
    if (SUCCEEDED(SHGetKnownFolderItem(FOLDERID_Pictures, KF_FLAG_DONT_VERIFY, nullptr, IID_PPV_ARGS(&pictures))))
        picker->SetDefaultFolder(pictures.Get());
    const HRESULT shown = picker->Show(owner);
    if (shown == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return ResultsSaveStatus::Cancelled;
    ComPtr<IShellItem> item;
    PWSTR path{};
    if (FAILED(shown) || FAILED(picker->GetResult(&item)) || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)))
        return ResultsSaveStatus::Failed;
    struct FreePath { PWSTR path; ~FreePath() { CoTaskMemFree(path); } } freePath{path};
    return writeResultsFile(path, card, language, rtl, kind, image) ? ResultsSaveStatus::Saved : ResultsSaveStatus::Failed;
}
} // namespace boo
