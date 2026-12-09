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
constexpr UINT W = 64, H = 36;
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
int main(int argc,char** argv) {try {
 must(argc==2,"d3d-fixture <case>");std::string name=argv[1];bool composite=name.starts_with("composite"),down=name.starts_with("down");UINT width=down?32:W,height=down?18:H;
 ComPtr<IDXGIFactory4> factory;ComPtr<ID3D12Device> dev;ck(CreateDXGIFactory1(IID_PPV_ARGS(&factory)),"factory");
 for(UINT i=0;;i++){ComPtr<IDXGIAdapter1> a;if(factory->EnumAdapters1(i,&a)==DXGI_ERROR_NOT_FOUND)break;DXGI_ADAPTER_DESC1 d{};a->GetDesc1(&d);if(!(d.Flags&DXGI_ADAPTER_FLAG_SOFTWARE)&&SUCCEEDED(D3D12CreateDevice(a.Get(),D3D_FEATURE_LEVEL_11_0,IID_PPV_ARGS(&dev)))){fwprintf(stderr,L"Reference GPU: %ls\n",d.Description);break;}}
 must(bool(dev),"hardware D3D12 unavailable");ComPtr<ID3D12CommandQueue> queue;D3D12_COMMAND_QUEUE_DESC q{};ck(dev->CreateCommandQueue(&q,IID_PPV_ARGS(&queue)),"queue");
 ComPtr<ID3D12CommandAllocator> alloc;ComPtr<ID3D12GraphicsCommandList> cmd;ck(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,IID_PPV_ARGS(&alloc)),"alloc");ck(dev->CreateCommandList(0,D3D12_COMMAND_LIST_TYPE_DIRECT,alloc.Get(),nullptr,IID_PPV_ARGS(&cmd)),"command list");
 std::vector<R> keep;auto resource=[&](D3D12_RESOURCE_DESC d,D3D12_HEAP_TYPE heap,D3D12_RESOURCE_STATES state){D3D12_HEAP_PROPERTIES p{};p.Type=heap;p.CreationNodeMask=p.VisibleNodeMask=1;R r;ck(dev->CreateCommittedResource(&p,D3D12_HEAP_FLAG_NONE,&d,state,nullptr,IID_PPV_ARGS(&r)),"resource");keep.push_back(r);return r;};
 auto trans=[&](R r,D3D12_RESOURCE_STATES a,D3D12_RESOURCE_STATES b){D3D12_RESOURCE_BARRIER x{};x.Type=D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;x.Transition={r.Get(),D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,a,b};cmd->ResourceBarrier(1,&x);};
 auto heap=[&](D3D12_DESCRIPTOR_HEAP_TYPE type,UINT count,bool visible){D3D12_DESCRIPTOR_HEAP_DESC h{};h.Type=type;h.NumDescriptors=count;h.Flags=visible?D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE:D3D12_DESCRIPTOR_HEAP_FLAG_NONE;ComPtr<ID3D12DescriptorHeap> ret;ck(dev->CreateDescriptorHeap(&h,IID_PPV_ARGS(&ret)),"heap");return ret;};
 auto srv=heap(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV,6,true),rtv=heap(D3D12_DESCRIPTOR_HEAP_TYPE_RTV,1,false);
 D3D12_DESCRIPTOR_RANGE range{D3D12_DESCRIPTOR_RANGE_TYPE_SRV,6,0,0,0};D3D12_ROOT_PARAMETER rootParams[2]{};rootParams[0].ParameterType=D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;rootParams[0].Constants={0,0,28};rootParams[1].ParameterType=D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;rootParams[1].DescriptorTable={1,&range};
 D3D12_STATIC_SAMPLER_DESC sam{};sam.Filter=D3D12_FILTER_MIN_MAG_MIP_LINEAR;sam.AddressU=sam.AddressV=sam.AddressW=D3D12_TEXTURE_ADDRESS_MODE_CLAMP;sam.ComparisonFunc=D3D12_COMPARISON_FUNC_ALWAYS;sam.MaxAnisotropy=1;sam.MaxLOD=D3D12_FLOAT32_MAX;sam.ShaderVisibility=D3D12_SHADER_VISIBILITY_ALL;
 D3D12_ROOT_SIGNATURE_DESC rs{2,rootParams,1,&sam,D3D12_ROOT_SIGNATURE_FLAG_NONE};ComPtr<ID3DBlob> blob,errors;ck(D3D12SerializeRootSignature(&rs,D3D_ROOT_SIGNATURE_VERSION_1,&blob,&errors),"root serialize");ComPtr<ID3D12RootSignature> signature;ck(dev->CreateRootSignature(0,blob->GetBufferPointer(),blob->GetBufferSize(),IID_PPV_ARGS(&signature)),"root");
 auto vs=read(composite?"composite-vs.cso":"fullscreen.cso"),ps=read(composite?"composite-ps.cso":down?"down.cso":"up.cso");D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};pd.pRootSignature=signature.Get();pd.VS={vs.data(),vs.size()};pd.PS={ps.data(),ps.size()};pd.BlendState.RenderTarget[0].RenderTargetWriteMask=D3D12_COLOR_WRITE_ENABLE_ALL;if(name=="up-add"){auto& b=pd.BlendState.RenderTarget[0];b.BlendEnable=TRUE;b.SrcBlend=D3D12_BLEND_ONE;b.DestBlend=D3D12_BLEND_ONE;b.BlendOp=D3D12_BLEND_OP_ADD;b.SrcBlendAlpha=D3D12_BLEND_ONE;b.DestBlendAlpha=D3D12_BLEND_ZERO;b.BlendOpAlpha=D3D12_BLEND_OP_ADD;}pd.SampleMask=UINT_MAX;pd.RasterizerState.FillMode=D3D12_FILL_MODE_SOLID;pd.RasterizerState.CullMode=D3D12_CULL_MODE_NONE;pd.RasterizerState.DepthClipEnable=TRUE;pd.PrimitiveTopologyType=D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;pd.NumRenderTargets=1;pd.RTVFormats[0]=DXGI_FORMAT_R16G16B16A16_FLOAT;pd.SampleDesc.Count=1;ComPtr<ID3D12PipelineState> pipeline;ck(dev->CreateGraphicsPipelineState(&pd,IID_PPV_ARGS(&pipeline)),"pipeline");
 auto uploadTexture=[&](const char* file,DXGI_FORMAT format){auto bytes=read(file);auto desc=texture(format,W,H,1,1);auto t=resource(desc,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_COPY_DEST);D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};UINT rows;UINT64 row,total;dev->GetCopyableFootprints(&desc,0,1,0,&fp,&rows,&row,&total);must(bytes.size()==rows*row,"input dimensions");auto up=resource(buffer(total),D3D12_HEAP_TYPE_UPLOAD,D3D12_RESOURCE_STATE_GENERIC_READ);uint8_t* p;ck(up->Map(0,nullptr,(void**)&p),"map upload");for(UINT y=0;y<rows;y++)memcpy(p+fp.Offset+y*fp.Footprint.RowPitch,bytes.data()+y*row,row);up->Unmap(0,nullptr);D3D12_TEXTURE_COPY_LOCATION dst{},src{};dst.pResource=t.Get();dst.Type=D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;src.pResource=up.Get();src.Type=D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;src.PlacedFootprint=fp;cmd->CopyTextureRegion(&dst,0,0,0,&src,nullptr);trans(t,D3D12_RESOURCE_STATE_COPY_DEST,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE|D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);return t;};
 auto hdr=uploadTexture("hdr.rgba16f",DXGI_FORMAT_R16G16B16A16_FLOAT),depth=uploadTexture("depth.r32f",DXGI_FORMAT_R32_FLOAT);auto hc=srv->GetCPUDescriptorHandleForHeapStart();UINT step=dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
 for(UINT i=0;i<6;i++){bool isDepth=composite&&(i==0||i==3);D3D12_SHADER_RESOURCE_VIEW_DESC d{};d.Format=isDepth?DXGI_FORMAT_R32_FLOAT:DXGI_FORMAT_R16G16B16A16_FLOAT;d.Shader4ComponentMapping=D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;d.ViewDimension=D3D12_SRV_DIMENSION_TEXTURE2D;d.Texture2D.MipLevels=1;dev->CreateShaderResourceView(isDepth?depth.Get():hdr.Get(),&d,hc);hc.ptr+=step;}
 auto td=texture(DXGI_FORMAT_R16G16B16A16_FLOAT,width,height,1,1,D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);auto out=resource(td,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_RENDER_TARGET);auto rtvHandle=rtv->GetCPUDescriptorHandleForHeapStart();dev->CreateRenderTargetView(out.Get(),nullptr,rtvHandle);if(name=="up-add"){const float clear[]={.25f,.5f,.125f,.75f};cmd->ClearRenderTargetView(rtvHandle,clear,0,nullptr);}
 auto cb=read(name+".constants");must(cb.size()==112,"constants");ID3D12DescriptorHeap* heaps[]={srv.Get()};cmd->SetDescriptorHeaps(1,heaps);cmd->SetGraphicsRootSignature(signature.Get());cmd->SetGraphicsRoot32BitConstants(0,28,cb.data(),0);cmd->SetGraphicsRootDescriptorTable(1,srv->GetGPUDescriptorHandleForHeapStart());cmd->SetPipelineState(pipeline.Get());D3D12_VIEWPORT vp{0,0,float(width),float(height),0,1};D3D12_RECT rect{0,0,LONG(width),LONG(height)};cmd->RSSetViewports(1,&vp);cmd->RSSetScissorRects(1,&rect);cmd->OMSetRenderTargets(1,&rtvHandle,FALSE,nullptr);cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);cmd->DrawInstanced(3,1,0,0);trans(out,D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_COPY_SOURCE);
 D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};UINT64 total;dev->GetCopyableFootprints(&td,0,1,0,&fp,nullptr,nullptr,&total);auto readback=resource(buffer(total),D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);D3D12_TEXTURE_COPY_LOCATION dst{},src{};dst.pResource=readback.Get();dst.Type=D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;dst.PlacedFootprint=fp;src.pResource=out.Get();src.Type=D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;cmd->CopyTextureRegion(&dst,0,0,0,&src,nullptr);ck(cmd->Close(),"close");ID3D12CommandList* lists[]{cmd.Get()};queue->ExecuteCommandLists(1,lists);ComPtr<ID3D12Fence> fence;ck(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)),"fence");ck(queue->Signal(fence.Get(),1),"signal");HANDLE event=CreateEventA(nullptr,FALSE,FALSE,nullptr);ck(fence->SetEventOnCompletion(1,event),"event");must(WaitForSingleObject(event,30000)==WAIT_OBJECT_0,"GPU timeout");CloseHandle(event);ck(dev->GetDeviceRemovedReason(),"GPU completed");uint8_t* mapped;ck(readback->Map(0,nullptr,(void**)&mapped),"readback");std::ofstream file("d3d-"+name+".rgba16f",std::ios::binary);for(UINT y=0;y<height;y++)file.write((char*)mapped+fp.Offset+y*fp.Footprint.RowPitch,width*8);must(bool(file),"write");readback->Unmap(0,nullptr);printf("PASS D3D12 %s %ux%u\n",name.c_str(),width,height);return 0;
 }catch(const std::exception& e){fprintf(stderr,"FAIL %s\n",e.what());return 1;}}
