// Draw exactly the Metal fixture's exported GPU packets on an offscreen D3D12 device.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <wrl/client.h>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <vector>
using Microsoft::WRL::ComPtr;
namespace fs = std::filesystem;
using Bytes = std::vector<uint8_t>;
using R = ComPtr<ID3D12Resource>;
constexpr UINT W = 320, H = 180;
void must(bool b, const char *m) {
    if (!b)
        throw std::runtime_error(m);
}
void ck(HRESULT h, const char *m) {
    if (FAILED(h)) {
        fprintf(stderr, "%s: 0x%08lx\n", m, h);
        throw std::runtime_error(m);
    }
}
Bytes read(fs::path p) {
    std::ifstream f(p, std::ios::binary | std::ios::ate);
    must(bool(f), "input missing");
    auto n = f.tellg();
    must(n > 0, "empty input");
    Bytes v(size_t(n), 0);
    f.seekg(0);
    f.read((char *)v.data(), n);
    must(bool(f), "read");
    return v;
}
uint32_t word(const Bytes &b, size_t n) {
    must(4 * n + 4 <= b.size(), "word range");
    uint32_t v;
    memcpy(&v, b.data() + 4 * n, 4);
    return v;
}
D3D12_RESOURCE_DESC buffer(UINT64 n) {
    D3D12_RESOURCE_DESC d{};
    d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    d.Width = n;
    d.Height = d.DepthOrArraySize = d.MipLevels = d.SampleDesc.Count = 1;
    d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    return d;
}
D3D12_RESOURCE_DESC texture(DXGI_FORMAT fmt, UINT w, UINT h, UINT a, UINT m,
                            D3D12_RESOURCE_FLAGS fl = D3D12_RESOURCE_FLAG_NONE) {
    auto d = buffer(w);
    d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    d.Format = fmt;
    d.Height = h;
    d.DepthOrArraySize = (UINT16)a;
    d.MipLevels = (UINT16)m;
    d.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    d.Flags = fl;
    return d;
}
int main(int argc, char **argv) {
    try {
        must(argc == 2 || argc == 3, "mesh-d3d <original-texture-directory> [cut]");
        bool cut = argc == 3 && std::string(argv[2]) == "cut",
             facade = argc == 3 && std::string(argv[2]) == "facade";
        const std::string mode = argc == 3 ? argv[2] : "opaque";
        bool glass = mode.starts_with("glass"), replay = mode == "glass-fixed",
             reject = mode == "glass-reject", cropped = mode == "glass-crop", oneSided = mode == "glass-one";
        const bool twoSided = glass && fs::exists("orchid-two-sided.bin") && word(read("orchid-two-sided.bin"),0) == 1;
        fs::path assets = argv[1];
        ComPtr<IDXGIFactory4> factory;
        ComPtr<ID3D12Device> dev;
        ck(CreateDXGIFactory1(IID_PPV_ARGS(&factory)), "factory");
        for (UINT i = 0;; i++) {
            ComPtr<IDXGIAdapter1> a;
            if (factory->EnumAdapters1(i, &a) == DXGI_ERROR_NOT_FOUND)
                break;
            DXGI_ADAPTER_DESC1 details{};
            a->GetDesc1(&details);
            if (!(details.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) &&
                SUCCEEDED(D3D12CreateDevice(a.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev)))) {
                fwprintf(stderr, L"Reference GPU: %ls\n", details.Description);
                break;
            }
        }
        must(bool(dev), "hardware D3D12 unavailable");
        ComPtr<ID3D12CommandQueue> queue;
        D3D12_COMMAND_QUEUE_DESC q{};
        ck(dev->CreateCommandQueue(&q, IID_PPV_ARGS(&queue)), "queue");
        ComPtr<ID3D12CommandAllocator> alloc;
        ComPtr<ID3D12GraphicsCommandList> cmd;
        ck(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&alloc)), "alloc");
        ck(dev->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc.Get(), nullptr,
                                  IID_PPV_ARGS(&cmd)),
           "list");
        std::vector<R> retained;
        auto resource = [&](D3D12_RESOURCE_DESC d, D3D12_HEAP_TYPE ht, D3D12_RESOURCE_STATES state) {
            D3D12_HEAP_PROPERTIES hp{};
            hp.Type = ht;
            hp.CreationNodeMask = hp.VisibleNodeMask = 1;
            R r;
            ck(dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &d, state, nullptr,
                                            IID_PPV_ARGS(&r)),
               "resource");
            retained.push_back(r);
            return r;
        };
        auto transition = [&](R a, D3D12_RESOURCE_STATES from, D3D12_RESOURCE_STATES to) {
            D3D12_RESOURCE_BARRIER b{};
            b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
            b.Transition = {a.Get(), D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES, from, to};
            cmd->ResourceBarrier(1, &b);
        };
        auto heap = [&](D3D12_DESCRIPTOR_HEAP_TYPE type, UINT count, bool visible) {
            D3D12_DESCRIPTOR_HEAP_DESC h{};
            h.Type = type;
            h.NumDescriptors = count;
            h.Flags =
                visible ? D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE : D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
            ComPtr<ID3D12DescriptorHeap> ret;
            ck(dev->CreateDescriptorHeap(&h, IID_PPV_ARGS(&ret)), "descriptor heap");
            return ret;
        };
        auto srv = heap(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, 19, true),
             rtv = heap(D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 10, false),
             dsv = heap(D3D12_DESCRIPTOR_HEAP_TYPE_DSV, 1, false);
        auto handle = [&](auto &h, UINT i) {
            auto c = h->GetCPUDescriptorHandleForHeapStart();
            c.ptr += i * dev->GetDescriptorHandleIncrementSize(h->GetDesc().Type);
            return c;
        };
        D3D12_DESCRIPTOR_RANGE range{D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 19, 0, 0, 0};
        D3D12_ROOT_PARAMETER rp[4]{};
        for (unsigned i = 0; i < 2; i++) {
            rp[i].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
            rp[i].Constants = {i, 0, i ? 5u : 40u};
        }
        rp[2].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        rp[2].DescriptorTable = {1, &range};
        rp[3].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
        rp[3].Descriptor = {0, 0};
        D3D12_STATIC_SAMPLER_DESC sam[4]{};
        for (UINT i = 0; i < 4; i++) {
            auto &s = sam[i];
            s.ShaderRegister = i;
            s.Filter = i == 1 ? D3D12_FILTER_ANISOTROPIC : D3D12_FILTER_MIN_MAG_MIP_LINEAR;
            s.AddressU = i == 0 ? D3D12_TEXTURE_ADDRESS_MODE_CLAMP : D3D12_TEXTURE_ADDRESS_MODE_WRAP;
            s.AddressV =
                (i == 0 || i == 2) ? D3D12_TEXTURE_ADDRESS_MODE_CLAMP : D3D12_TEXTURE_ADDRESS_MODE_WRAP;
            s.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
            s.ComparisonFunc = D3D12_COMPARISON_FUNC_ALWAYS;
            s.MaxAnisotropy = i == 1 ? 16 : 1;
            s.MaxLOD = D3D12_FLOAT32_MAX;
            s.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
        }
        D3D12_ROOT_SIGNATURE_DESC rs{4, rp, 4, sam, D3D12_ROOT_SIGNATURE_FLAG_NONE};
        ComPtr<ID3DBlob> root, err;
        ck(D3D12SerializeRootSignature(&rs, D3D_ROOT_SIGNATURE_VERSION_1, &root, &err), "serialize");
        ComPtr<ID3D12RootSignature> signature;
        ck(dev->CreateRootSignature(0, root->GetBufferPointer(), root->GetBufferSize(),
                                    IID_PPV_ARGS(&signature)),
           "root");
        auto vs = read((cut || facade || glass) ? "../vs.cso" : "vs.cso"),
             ps = read(facade  ? "../facade.cso"
                       : cut   ? "../cut.cso"
                       : glass ? "../ps.cso"
                               : "ps.cso");
        D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};
        pd.pRootSignature = signature.Get();
        pd.VS = {vs.data(), vs.size()};
        pd.PS = {ps.data(), ps.size()};
        pd.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
        pd.SampleMask = UINT_MAX;
        pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
        pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
        pd.RasterizerState.DepthClipEnable = TRUE;
        pd.DepthStencilState.DepthEnable = TRUE;
        pd.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ALL;
        pd.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_LESS_EQUAL;
        pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
        pd.NumRenderTargets = 8;
        for (UINT i = 0; i < 8; i++)
            pd.RTVFormats[i] = (i == 1 || i == 7) ? DXGI_FORMAT_R32_FLOAT
                                                  : (i == 5 ? DXGI_FORMAT_R32G32B32A32_UINT
                                                            : DXGI_FORMAT_R16G16B16A16_FLOAT);
        pd.DSVFormat = DXGI_FORMAT_D32_FLOAT;
        pd.SampleDesc.Count = 1;
        ComPtr<ID3D12PipelineState> pipeline;
        ck(dev->CreateGraphicsPipelineState(&pd, IID_PPV_ARGS(&pipeline)), "PSO");
        ComPtr<ID3D12PipelineState> prepass, cutColor;
        if (cut || facade || glass) {
            auto pre = pd;
            auto code = read("../depth-cut.cso");
            pre.PS = (facade || glass) ? D3D12_SHADER_BYTECODE{}
                                       : D3D12_SHADER_BYTECODE{code.data(), code.size()};
            pre.NumRenderTargets = 0;
            for (auto &fmt : pre.RTVFormats)
                fmt = DXGI_FORMAT_UNKNOWN;
            ck(dev->CreateGraphicsPipelineState(&pre, IID_PPV_ARGS(&prepass)), "depth-only cutout PSO");
            auto col = pd;
            col.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_EQUAL;
            col.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ZERO;
            ck(dev->CreateGraphicsPipelineState(&col, IID_PPV_ARGS(&cutColor)),
               "depth-equal cutout PSO");
        }
        ComPtr<ID3D12PipelineState> skyPipe, glassPipe;
        if (glass) {
            auto skyVS = read("../sky-vs.cso"), skyPS = read("../sky-ps.cso"), gl = read("../glass.cso");
            auto sky = pd;
            sky.VS = {skyVS.data(), skyVS.size()};
            sky.PS = {skyPS.data(), skyPS.size()};
            sky.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ZERO;
            ck(dev->CreateGraphicsPipelineState(&sky, IID_PPV_ARGS(&skyPipe)), "sky");
            auto g = pd;
            g.PS = {gl.data(), gl.size()};
            g.RasterizerState.CullMode = twoSided && !oneSided ? D3D12_CULL_MODE_NONE : D3D12_CULL_MODE_BACK;
            ck(dev->CreateGraphicsPipelineState(&g, IID_PPV_ARGS(&glassPipe)), "glass");
        }
        auto upload = [&](const Bytes &data) {
            auto r =
                resource(buffer(data.size()), D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ);
            void *dst;
            ck(r->Map(0, nullptr, &dst), "map buffer");
            memcpy(dst, data.data(), data.size());
            r->Unmap(0, nullptr);
            return r;
        };
        auto bufSRV = [&](UINT n, const Bytes &bytes, UINT stride) {
            auto r = upload(bytes);
            D3D12_SHADER_RESOURCE_VIEW_DESC sd{};
            sd.ViewDimension = D3D12_SRV_DIMENSION_BUFFER;
            sd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
            sd.Buffer.NumElements = UINT(bytes.size() / stride);
            sd.Buffer.StructureByteStride = stride;
            dev->CreateShaderResourceView(r.Get(), &sd, handle(srv, n));
        };
        bufSRV(0, read("orchid-vertices.bin"), 64);
        bufSRV(1, read("orchid-indices.bin"), 4);
        bufSRV(8, read("orchid-instances.bin"), 112);
        bufSRV(9, read("orchid-offsets.bin"), 4);
        for (UINT n : {2u, 11u, 12u, 13u, 14u, 15u, 16u})
            bufSRV(n, Bytes(256, 0), n == 15 ? 32u : 4u);
        auto counters = buffer(256);
        counters.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
        auto counter = resource(counters, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_COPY_DEST);
        auto zbuf = upload(Bytes(256, 0));
        cmd->CopyBufferRegion(counter.Get(), 0, zbuf.Get(), 0, 256);
        transition(counter, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
        auto texSRV = [&](UINT n, const char *name, D3D12_SRV_DIMENSION dim) {
            Bytes disk;
            UINT w = 1, h = 1, a = 1, m = 1;
            DXGI_FORMAT fmt = DXGI_FORMAT_R8G8B8A8_UNORM;
            size_t off = 0;
            if (glass && (n == 13 || n == 14)) {
                w = W;
                h = H;
                fmt = n == 13 ? DXGI_FORMAT_R16G16B16A16_FLOAT : DXGI_FORMAT_R32_FLOAT;
                disk = read(n == 13 ? "snapshot.rgba16f" : "snapshot.r32f");
                if (reject && n == 14)
                    std::fill(disk.begin(), disk.end(), 0);
            } else if (name) {
                disk = read(assets / name);
                must(disk.size() > 64 && memcmp(disk.data(), "BTEX001", 7) == 0, "Invalid source BTEX");
                fmt = (DXGI_FORMAT)word(disk, 4);
                w = word(disk, 5);
                h = word(disk, 6);
                a = word(disk, 7);
                m = word(disk, 8);
                off = 64;
            } else
                disk.resize(4);
            auto td = texture(fmt, w, h, a, m);
            auto t = resource(td, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_COPY_DEST);
            UINT count = a * m;
            std::vector<D3D12_PLACED_SUBRESOURCE_FOOTPRINT> fp(count);
            std::vector<UINT> rows(count);
            std::vector<UINT64> rb(count);
            UINT64 total;
            dev->GetCopyableFootprints(&td, 0, count, 0, fp.data(), rows.data(), rb.data(), &total);
            auto up = resource(buffer(total), D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ);
            uint8_t *raw;
            ck(up->Map(0, nullptr, (void **)&raw), "texture upload map");
            for (UINT k = 0; k < count; k++) {
                for (UINT y = 0; y < rows[k]; y++) {
                    must(off + rb[k] <= disk.size(), "short BTEX mip");
                    memcpy(raw + fp[k].Offset + y * fp[k].Footprint.RowPitch, disk.data() + off, rb[k]);
                    off += rb[k];
                }
            }
            up->Unmap(0, nullptr);
            must(off == disk.size(), "trailing BTEX data");
            for (UINT k = 0; k < count; k++) {
                D3D12_TEXTURE_COPY_LOCATION dst{}, src{};
                dst.pResource = t.Get();
                dst.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
                dst.SubresourceIndex = k;
                src.pResource = up.Get();
                src.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
                src.PlacedFootprint = fp[k];
                cmd->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
            }
            transition(t, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
            D3D12_SHADER_RESOURCE_VIEW_DESC sd{};
            sd.Format = fmt;
            sd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
            sd.ViewDimension = dim;
            if (dim == D3D12_SRV_DIMENSION_TEXTURE2DARRAY) {
                sd.Texture2DArray.MipLevels = m;
                sd.Texture2DArray.ArraySize = a;
            } else if (dim == D3D12_SRV_DIMENSION_TEXTURECUBEARRAY) {
                sd.TextureCubeArray.MipLevels = m;
                sd.TextureCubeArray.NumCubes = a / 6;
            } else
                sd.Texture2D.MipLevels = m;
            dev->CreateShaderResourceView(t.Get(), &sd, handle(srv, n));
        };
        texSRV(3, nullptr, D3D12_SRV_DIMENSION_TEXTURE2D);
        const char *names[] = {"pbr_albedo_alpha.btex", "pbr_normal.btex", "pbr_ormt.btex",
                               "pbr_ibl_env.btex", "city_rooms.btex"};
        UINT locs[] = {4, 5, 6, 7, 10};
        for (int i = 0; i < 5; i++)
            texSRV(locs[i], names[i], D3D12_SRV_DIMENSION_TEXTURE2DARRAY);
        texSRV(17, "ms_ggx_lut.btex", D3D12_SRV_DIMENSION_TEXTURE2D);
        texSRV(18, "local_probes.btex", D3D12_SRV_DIMENSION_TEXTURECUBEARRAY);
        R snap[2];
        if (glass)
            for (UINT j = 0; j < 2; j++) {
                auto td = texture(pd.RTVFormats[j], W, H, 1, 1, cropped ? D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET : D3D12_RESOURCE_FLAG_NONE);
                snap[j] = resource(td, D3D12_HEAP_TYPE_DEFAULT, cropped ? D3D12_RESOURCE_STATE_RENDER_TARGET : D3D12_RESOURCE_STATE_COPY_DEST);
                if(cropped){float poison[4]={9,9,9,9};if(j)poison[0]=-7;
                    auto h=handle(rtv,8+j);dev->CreateRenderTargetView(snap[j].Get(),nullptr,h);
                    cmd->ClearRenderTargetView(h,poison,0,nullptr);
                    transition(snap[j],D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_COPY_DEST);
                }
                if (replay || reject) {
                    texSRV(13 + j, nullptr, D3D12_SRV_DIMENSION_TEXTURE2D);
                } else {
                    D3D12_SHADER_RESOURCE_VIEW_DESC sd{};
                    sd.Format = td.Format;
                    sd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
                    sd.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
                    sd.Texture2D.MipLevels = 1;
                    dev->CreateShaderResourceView(snap[j].Get(), &sd, handle(srv, 13 + j));
                }
            }
        R outs[8];
        D3D12_CPU_DESCRIPTOR_HANDLE c[8];
        float clear[] = {-1, -1, -1, -1};
        for (UINT i = 0; i < 8; i++) {
            auto desc = texture(pd.RTVFormats[i], W, H, 1, 1, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
            outs[i] = resource(desc, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_RENDER_TARGET);
            c[i] = handle(rtv, i);
            dev->CreateRenderTargetView(outs[i].Get(), nullptr, c[i]);
            cmd->ClearRenderTargetView(c[i], clear, 0, nullptr);
        }
        auto dt = resource(texture(pd.DSVFormat, W, H, 1, 1, D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL),
                           D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_DEPTH_WRITE);
        auto dh = handle(dsv, 0);
        dev->CreateDepthStencilView(dt.Get(), nullptr, dh);
        cmd->ClearDepthStencilView(dh, D3D12_CLEAR_FLAG_DEPTH, 1, 0, 0, nullptr);
        cmd->OMSetRenderTargets(8, c, FALSE, &dh);
        cmd->SetGraphicsRootSignature(signature.Get());
        cmd->SetPipelineState(pipeline.Get());
        auto rawHeap = srv.Get();
        cmd->SetDescriptorHeaps(1, &rawHeap);
        cmd->SetGraphicsRootDescriptorTable(2, srv->GetGPUDescriptorHandleForHeapStart());
        cmd->SetGraphicsRootUnorderedAccessView(3, counter->GetGPUVirtualAddress());
        D3D12_VIEWPORT vp{0, 0, (float)W, (float)H, 0, 1};
        D3D12_RECT rect{0, 0, W, H};
        cmd->RSSetViewports(1, &vp);
        cmd->RSSetScissorRects(1, &rect);
        cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        auto scene = read("orchid-scene.bin"), counts = read("orchid-counts.bin");
        must(scene.size() == 160 && counts.size() % 4 == 0, "packet size");
        cmd->SetGraphicsRoot32BitConstants(0, 40, scene.data(), 0);
        auto instanceBytes = read("orchid-instances.bin");
        auto drawAll = [&](bool refractive = false) {
            for (UINT n = 0; n < counts.size() / 4; n++) {
                auto m = word(instanceBytes, 28 * n + 25);
                bool g = m == 3 || m == 4 || m == 18 || m == 35 || m == 40;
                if (glass && g != refractive)
                    continue;
                struct {
                    float kit[4];
                    UINT base;
                } draw{{18.5f, 0, 60, .08f}, n};
                cmd->SetGraphicsRoot32BitConstants(1, 5, &draw, 0);
                cmd->DrawInstanced(word(counts, n), 1, 0, 0);
            }
        };
        if (cut || facade || glass) {
            cmd->OMSetRenderTargets(0, nullptr, FALSE, &dh);
            cmd->SetPipelineState(prepass.Get());
            drawAll();
            cmd->OMSetRenderTargets(8, c, FALSE, &dh);
            cmd->SetPipelineState(cutColor.Get());
        }
        drawAll();
        if (glass) {
            cmd->SetPipelineState(skyPipe.Get());
            cmd->DrawInstanced(3, 1, 0, 0);
            for (UINT j = 0; j < 2; j++) {
                transition(outs[j], D3D12_RESOURCE_STATE_RENDER_TARGET,
                           D3D12_RESOURCE_STATE_COPY_SOURCE);
                if(cropped){
                    auto box=read("orchid-glass-box.bin");must(box.size()==16,"invalid copy box");
                    D3D12_BOX b{word(box,0),word(box,1),0,word(box,2),word(box,3),1};
                    must(b.right>b.left && b.bottom>b.top && b.right<=W && b.bottom<=H,"invalid copy extent");
                    D3D12_TEXTURE_COPY_LOCATION to{},from{};to.pResource=snap[j].Get();from.pResource=outs[j].Get();
                    to.Type=from.Type=D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
                    cmd->CopyTextureRegion(&to,b.left,b.top,0,&from,&b);
                } else cmd->CopyResource(snap[j].Get(), outs[j].Get());
                transition(outs[j], D3D12_RESOURCE_STATE_COPY_SOURCE,
                           D3D12_RESOURCE_STATE_RENDER_TARGET);
                transition(snap[j], D3D12_RESOURCE_STATE_COPY_DEST,
                           D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
            }
            cmd->SetPipelineState(glassPipe.Get());
            drawAll(true);
        }
        std::vector<R> reads;
        std::vector<D3D12_PLACED_SUBRESOURCE_FOOTPRINT> layouts;
        std::vector<UINT> readSlots = {0u, 1u, 7u};
        if (cut || facade || glass)
            readSlots.push_back(8);
        if (facade)
            for (UINT j = 2; j <= 6; j++)
                readSlots.push_back(j);
        if (glass) {
            readSlots.push_back(9);
            readSlots.push_back(10);
        }
        for (UINT i : readSlots) {

            auto readTarget = i >= 9 ? snap[i - 9] : i == 8 ? dt : outs[i];
            transition(readTarget,
                       i >= 9   ? D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE
                       : i == 8 ? D3D12_RESOURCE_STATE_DEPTH_WRITE
                                : D3D12_RESOURCE_STATE_RENDER_TARGET,
                       D3D12_RESOURCE_STATE_COPY_SOURCE);
            auto desc = readTarget->GetDesc();
            D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp;
            UINT64 size;
            dev->GetCopyableFootprints(&desc, 0, 1, 0, &fp, nullptr, nullptr, &size);
            auto dest = resource(buffer(size), D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_STATE_COPY_DEST);
            D3D12_TEXTURE_COPY_LOCATION d{}, s{};
            d.pResource = dest.Get();
            d.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
            d.PlacedFootprint = fp;
            s.pResource = readTarget.Get();
            s.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
            cmd->CopyTextureRegion(&d, 0, 0, 0, &s, nullptr);
            reads.push_back(dest);
            layouts.push_back(fp);
        }
        ck(cmd->Close(), "close");
        ID3D12CommandList *lists[] = {cmd.Get()};
        queue->ExecuteCommandLists(1, lists);
        ComPtr<ID3D12Fence> fence;
        ck(dev->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence)), "fence");
        ck(queue->Signal(fence.Get(), 1), "signal");
        HANDLE event = CreateEventA(nullptr, FALSE, FALSE, nullptr);
        ck(fence->SetEventOnCompletion(1, event), "completion");
        must(WaitForSingleObject(event, 30000) == WAIT_OBJECT_0, "timeout");
        CloseHandle(event);
        ck(dev->GetDeviceRemovedReason(), "completed draw");
        const char *filenames[] = {"d3d.rgba16f",      "d3d-distance.r32f", "d3d-target2.bin",
                                   "d3d-target3.bin",  "d3d-target4.bin",   "d3d-target5.bin",
                                   "d3d-target6.bin",  "d3d-dof.r32f",      "d3d-depth.d32f",
                                   "d3d-base.rgba16f", "d3d-base.r32f"};
        for (size_t i = 0; i < readSlots.size(); i++) {
            uint8_t *start;
            ck(reads[i]->Map(0, nullptr, (void **)&start), "readback");
            std::ofstream out(std::string(cropped ? "crop-" : oneSided ? "one-" : replay ? "fixed-"
                                          : reject ? "reject-"
                                                   : "") +
                                  filenames[readSlots[i]],
                              std::ios::binary);
            for (UINT y = 0; y < H; y++)
                out.write((char *)start + y * layouts[i].Footprint.RowPitch,
                          W * (readSlots[i] == 5 ? 16
                                                 : (readSlots[i] == 1 || readSlots[i] == 7 ||
                                                            readSlots[i] == 8 || readSlots[i] == 10
                                                        ? 4
                                                        : 8)));
            must(bool(out), "save");
            reads[i]->Unmap(0, nullptr);
        }
        puts("D3D12 packet draw completed");
        return 0;
    } catch (const std::exception &e) {
        fprintf(stderr, "D3D12 fixture failed: %s\n", e.what());
        return 1;
    }
}
