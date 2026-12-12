#include "AssetsBridge.h"
#include "boo/bmesh.hpp"
#include "boo/btex.hpp"
#include "boo/startup_progress.hpp"

#include <algorithm>
#include <cstring>
#include <exception>
#include <filesystem>
#include <memory>
#include <string>
#include <utility>
#include <vector>

// Thin Mac shims for startup_progress hooks called by bmesh.cpp and btex.cpp
// (src/core/startup_progress.cpp depends on Win32 headers).
namespace boo {
void startupReading(const std::filesystem::path&) {}
void startupAssetLoaded(const std::filesystem::path&) {}
} // namespace boo

struct BooBmeshHandle {
    boo::Bmesh mesh;
    std::vector<BooBmeshSubmesh> submeshes;
};

struct BooBtexHandle {
    boo::Btex tex;
    std::vector<BooBtexMip> mips;
};

namespace {

void writeError(char* buf, size_t bufSize, const std::string& msg) noexcept
{
    if (!buf || bufSize == 0) {
        return;
    }
    const size_t copyLen = std::min(msg.size(), bufSize - 1);
    if (copyLen > 0) {
        std::memcpy(buf, msg.data(), copyLen);
    }
    buf[copyLen] = '\0';
}

} // namespace

BooBmeshHandle* boo_bmesh_load(const char* path, BooBmeshView* out_view, char* error_buf, size_t error_buf_size)
{
    if (error_buf && error_buf_size > 0) {
        error_buf[0] = '\0';
    }
    if (!path || path[0] == '\0' || !out_view) {
        writeError(error_buf, error_buf_size, "Invalid arguments to boo_bmesh_load");
        return nullptr;
    }

    try {
        auto handle = std::make_unique<BooBmeshHandle>();
        std::string err;
        if (!boo::loadBmesh(std::filesystem::path(path), handle->mesh, &err)) {
            writeError(error_buf, error_buf_size, err.empty() ? "Failed to load bmesh" : err);
            return nullptr;
        }

        handle->submeshes.reserve(handle->mesh.submeshes.size());
        for (const boo::BmeshSubmesh& sub : handle->mesh.submeshes) {
            handle->submeshes.push_back(BooBmeshSubmesh{
                sub.firstIndex,
                sub.indexCount,
                sub.material,
                sub.part,
                sub.firstVertex,
                sub.vertexCount,
            });
        }

        std::memset(out_view, 0, sizeof(*out_view));
        out_view->vertices = handle->mesh.vertices.data();
        out_view->vertex_count = static_cast<uint32_t>(handle->mesh.vertices.size());
        out_view->vertex_stride = static_cast<uint32_t>(sizeof(boo::BmeshVertex));
        out_view->indices = handle->mesh.indices.data();
        out_view->index_count = static_cast<uint32_t>(handle->mesh.indices.size());
        out_view->submeshes = handle->submeshes.data();
        out_view->submesh_count = static_cast<uint32_t>(handle->submeshes.size());
        for (size_t i = 0; i < 6; ++i) {
            out_view->bounds[i] = handle->mesh.bounds[i];
        }
        out_view->payload_crc = handle->mesh.sourcePayloadCrc;
        return handle.release();
    } catch (const std::exception& e) {
        writeError(error_buf, error_buf_size, e.what());
        return nullptr;
    } catch (...) {
        writeError(error_buf, error_buf_size, "Unknown C++ exception in boo_bmesh_load");
        return nullptr;
    }
}

void boo_bmesh_free(BooBmeshHandle* handle)
{
    delete handle;
}

BooBtexHandle* boo_btex_load(const char* path, BooBtexView* out_view, char* error_buf, size_t error_buf_size)
{
    if (error_buf && error_buf_size > 0) {
        error_buf[0] = '\0';
    }
    if (!path || path[0] == '\0' || !out_view) {
        writeError(error_buf, error_buf_size, "Invalid arguments to boo_btex_load");
        return nullptr;
    }

    try {
        auto handle = std::make_unique<BooBtexHandle>();
        std::string err;
        if (!boo::loadBtex(std::filesystem::path(path), handle->tex, &err)) {
            writeError(error_buf, error_buf_size, err.empty() ? "Failed to load btex" : err);
            return nullptr;
        }

        const uint8_t* base = handle->tex.payload.data();
        handle->mips.reserve(handle->tex.subresources.size());
        for (const boo::BtexSubresource& sub : handle->tex.subresources) {
            handle->mips.push_back(BooBtexMip{
                base + sub.byteOffset,
                sub.byteOffset,
                sub.byteSize,
                sub.rowBytes,
                sub.numRows,
                sub.width,
                sub.height,
            });
        }

        std::memset(out_view, 0, sizeof(*out_view));
        out_view->dxgi_format = handle->tex.dxgiFormat;
        out_view->width = handle->tex.width;
        out_view->height = handle->tex.height;
        out_view->array_size = handle->tex.arraySize;
        out_view->mip_count = handle->tex.mipCount;
        out_view->payload = base;
        out_view->payload_size = static_cast<uint64_t>(handle->tex.payload.size());
        out_view->mips = handle->mips.data();
        out_view->total_subresources = static_cast<uint32_t>(handle->mips.size());
        return handle.release();
    } catch (const std::exception& e) {
        writeError(error_buf, error_buf_size, e.what());
        return nullptr;
    } catch (...) {
        writeError(error_buf, error_buf_size, "Unknown C++ exception in boo_btex_load");
        return nullptr;
    }
}

void boo_btex_free(BooBtexHandle* handle)
{
    delete handle;
}
