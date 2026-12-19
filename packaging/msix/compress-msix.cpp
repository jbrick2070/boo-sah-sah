// Repack an unsigned MakeAppx output with the Windows SDK's maximum compression.
// The SDK regenerates the block map and content types from the original streams.
#include <windows.h>
#include <shlwapi.h>
#include <appxpackaging.h>
#include <wrl/client.h>
#include <cstdio>

namespace {
using Microsoft::WRL::ComPtr;

void check(HRESULT result, const char* operation) {
    if (FAILED(result)) {
        std::fprintf(stderr, "%s failed (0x%08lx)\n", operation, static_cast<unsigned long>(result));
        throw result;
    }
}

struct FileInfo {
    LPWSTR name = nullptr;
    LPWSTR type = nullptr;
    ~FileInfo() {
        CoTaskMemFree(name);
        CoTaskMemFree(type);
    }
};

void compress(const wchar_t* input, const wchar_t* output) {
    ComPtr<IAppxFactory> factory;
    check(CoCreateInstance(__uuidof(AppxFactory), nullptr, CLSCTX_INPROC_SERVER,
                           IID_PPV_ARGS(&factory)), "Create AppxFactory");
    ComPtr<IStream> source;
    check(SHCreateStreamOnFileEx(input, STGM_READ | STGM_SHARE_DENY_WRITE, 0, FALSE, nullptr,
                                 &source), "Open original package");
    ComPtr<IAppxPackageReader> reader;
    check(factory->CreatePackageReader(source.Get(), &reader), "Read package");
    ComPtr<IAppxFile> signature;
    const HRESULT signedInput = reader->GetFootprintFile(APPX_FOOTPRINT_FILE_TYPE_SIGNATURE, &signature);
    if (SUCCEEDED(signedInput)) check(E_INVALIDARG, "Expected an unsigned package");
    if (signedInput != HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)) check(signedInput, "Check signature");

    ComPtr<IAppxFile> xml;
    ComPtr<IStream> manifest;
    check(reader->GetFootprintFile(APPX_FOOTPRINT_FILE_TYPE_MANIFEST, &xml), "Read manifest");
    check(xml->GetStream(&manifest), "Open manifest");
    ComPtr<IAppxFilesEnumerator> entries;
    check(reader->GetPayloadFiles(&entries), "Enumerate package");
    ComPtr<IUri> hash;
    check(CreateUri(L"http://www.w3.org/2001/04/xmlenc#sha256", Uri_CREATE_CANONICALIZE, 0, &hash),
          "Create SHA-256 URI");
    APPX_PACKAGE_SETTINGS settings{FALSE, hash.Get()};

    // Never overwrite the input, a previous release, or a pre-existing destination.
    ComPtr<IStream> target;
    check(SHCreateStreamOnFileEx(output, STGM_WRITE | STGM_SHARE_EXCLUSIVE | STGM_FAILIFTHERE,
                                 FILE_ATTRIBUTE_NORMAL, TRUE, nullptr, &target), "Create new output");
    try {
        ComPtr<IAppxPackageWriter> writer;
        check(factory->CreatePackageWriter(target.Get(), &settings, &writer), "Create package writer");
        BOOL more = FALSE;
        check(entries->GetHasCurrent(&more), "Read first file");
        while (more) {
            ComPtr<IAppxFile> file;
            ComPtr<IStream> stream;
            FileInfo info;
            check(entries->GetCurrent(&file), "Read package entry");
            check(file->GetName(&info.name), "Read file name");
            check(file->GetContentType(&info.type), "Read content type");
            check(file->GetStream(&stream), "Open payload");
            check(writer->AddPayloadFile(info.name, info.type, APPX_COMPRESSION_OPTION_MAXIMUM,
                                         stream.Get()), "Compress payload");
            check(entries->MoveNext(&more), "Advance to next file");
        }
        check(writer->Close(manifest.Get()), "Finalize package");
    } catch (...) {
        target.Reset();
        DeleteFileW(output);
        throw;
    }
}
} // namespace

int wmain(int argc, wchar_t** argv) {
    if (argc != 3) {
        std::fprintf(stderr, "Usage: boo_compress_msix <unsigned.msix> <new.msix>\n");
        return 2;
    }
    try {
        check(CoInitializeEx(nullptr, COINIT_MULTITHREADED), "Initialize COM");
        struct ComLifetime { ~ComLifetime() { CoUninitialize(); } } lifetime;
        compress(argv[1], argv[2]);
    } catch (HRESULT) {
        return 1;
    }
    return 0;
}
