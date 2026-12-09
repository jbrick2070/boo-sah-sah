#include <windows.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <wrl/client.h>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <vector>
#include <stdexcept>
using Microsoft::WRL::ComPtr;
void check(HRESULT h,const char* s){if(FAILED(h)){std::fprintf(stderr,"%s HRESULT 0x%08lx\n",s,(unsigned long)h);throw std::runtime_error(s);}}
struct Out {float base[4],orm[4],hash;unsigned glow,pad[2];};
static_assert(sizeof(Out)==48);
int main(int argc,char** argv){try{
 if(argc!=3)return 2;std::ifstream input(argv[1],std::ios::binary|std::ios::ate); if(!input)throw std::runtime_error("shader missing");
 auto n=input.tellg();input.seekg(0);std::vector<char> shader((size_t)n);input.read(shader.data(),n);
 ComPtr<IDXGIFactory4> factory;check(CreateDXGIFactory1(IID_PPV_ARGS(&factory)),"factory");ComPtr<ID3D12Device> dev;ComPtr<IDXGIAdapter1> adapter;
 for(UINT i=0;factory->EnumAdapters1(i,&adapter)!=DXGI_ERROR_NOT_FOUND;++i){DXGI_ADAPTER_DESC1 desc{};adapter->GetDesc1(&desc);if(!(desc.Flags&DXGI_ADAPTER_FLAG_SOFTWARE)&&SUCCEEDED(D3D12CreateDevice(adapter.Get(),D3D_FEATURE_LEVEL_11_0,IID_PPV_ARGS(&dev)))){std::fwprintf(stderr,L"Direct3D adapter: %ls\n",desc.Description);break;}adapter.Reset();}
 if(!dev)throw std::runtime_error("hardware D3D12 device unavailable");
 D3D12_COMMAND_QUEUE_DESC qd{};qd.Type=D3D12_COMMAND_LIST_TYPE_DIRECT;ComPtr<ID3D12CommandQueue> queue;check(dev->CreateCommandQueue(&qd,IID_PPV_ARGS(&queue)),"queue");
 D3D12_ROOT_PARAMETER root{};root.ParameterType=D3D12_ROOT_PARAMETER_TYPE_UAV;root.Descriptor.ShaderRegister=0;root.ShaderVisibility=D3D12_SHADER_VISIBILITY_ALL;
 D3D12_ROOT_SIGNATURE_DESC rs{};rs.NumParameters=1;rs.pParameters=&root;ComPtr<ID3DBlob> sig,errors;check(D3D12SerializeRootSignature(&rs,D3D_ROOT_SIGNATURE_VERSION_1,&sig,&errors),"serialize root");
 ComPtr<ID3D12RootSignature> signature;check(dev->CreateRootSignature(0,sig->GetBufferPointer(),sig->GetBufferSize(),IID_PPV_ARGS(&signature)),"root");
 D3D12_COMPUTE_PIPELINE_STATE_DESC ps{};ps.pRootSignature=signature.Get();ps.CS={shader.data(),shader.size()};ComPtr<ID3D12PipelineState> pipeline;check(dev->CreateComputePipelineState(&ps,IID_PPV_ARGS(&pipeline)),"pipeline");
 constexpr UINT count=20480;constexpr UINT64 bytes=UINT64(count)*sizeof(Out);
 D3D12_RESOURCE_DESC rd{};rd.Dimension=D3D12_RESOURCE_DIMENSION_BUFFER;rd.Width=bytes;rd.Height=1;rd.DepthOrArraySize=1;rd.MipLevels=1;rd.SampleDesc.Count=1;rd.Layout=D3D12_TEXTURE_LAYOUT_ROW_MAJOR;rd.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
 D3D12_HEAP_PROPERTIES hp{};hp.Type=D3D12_HEAP_TYPE_DEFAULT;ComPtr<ID3D12Resource> gpu;check(dev->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&rd,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,nullptr,IID_PPV_ARGS(&gpu)),"output");
 hp.Type=D3D12_HEAP_TYPE_READBACK;rd.Flags=D3D12_RESOURCE_FLAG_NONE;ComPtr<ID3D12Resource> read;check(dev->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&rd,D3D12_RESOURCE_STATE_COPY_DEST,nullptr,IID_PPV_ARGS(&read)),"readback");
 ComPtr<ID3D12CommandAllocator> alloc;check(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,IID_PPV_ARGS(&alloc)),"allocator");ComPtr<ID3D12GraphicsCommandList> list;check(dev->CreateCommandList(0,D3D12_COMMAND_LIST_TYPE_DIRECT,alloc.Get(),pipeline.Get(),IID_PPV_ARGS(&list)),"list");
 list->SetComputeRootSignature(signature.Get());list->SetComputeRootUnorderedAccessView(0,gpu->GetGPUVirtualAddress());list->Dispatch(count/64,1,1);
 D3D12_RESOURCE_BARRIER barrier{};barrier.Type=D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;barrier.Transition.pResource=gpu.Get();barrier.Transition.StateBefore=D3D12_RESOURCE_STATE_UNORDERED_ACCESS;barrier.Transition.StateAfter=D3D12_RESOURCE_STATE_COPY_SOURCE;barrier.Transition.Subresource=D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;list->ResourceBarrier(1,&barrier);list->CopyResource(read.Get(),gpu.Get());check(list->Close(),"close");
 ID3D12CommandList* lists[]{list.Get()};queue->ExecuteCommandLists(1,lists);ComPtr<ID3D12Fence> fence;check(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)),"fence");check(queue->Signal(fence.Get(),1),"signal");HANDLE event=CreateEvent(nullptr,FALSE,FALSE,nullptr);if(!event)throw std::runtime_error("event");if(fence->GetCompletedValue()<1){check(fence->SetEventOnCompletion(1,event),"event setup");if(WaitForSingleObject(event,30000)!=WAIT_OBJECT_0)throw std::runtime_error("GPU timeout");}CloseHandle(event);
 const Out* data=nullptr;D3D12_RANGE range{0,(SIZE_T)bytes};check(read->Map(0,&range,(void**)&data),"map");std::ofstream output(argv[2],std::ios::binary);output.write((const char*)data,bytes);if(!output)throw std::runtime_error("write failed");D3D12_RANGE none{0,0};read->Unmap(0,&none);std::printf("PASS hardware D3D12 %u shader outputs (%llu bytes)\n",count,(unsigned long long)bytes);return 0;
 }catch(const std::exception&e){std::fprintf(stderr,"FAIL %s\n",e.what());return 1;}}
