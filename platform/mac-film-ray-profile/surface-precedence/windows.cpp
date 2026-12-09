#define main rasterDiagnosticMain
#include "mesh-d3d.cpp"
#undef main
#include "Cases.hpp"

int main(int argc, char **argv) {
    try {
        must(argc==4,"windows <compiled shader> <cases> <results>");
        const auto cases=surface::load(argv[2]);
        ComPtr<IDXGIFactory4> factory;
        ck(CreateDXGIFactory1(IID_PPV_ARGS(&factory)),"DXGI factory");
        ComPtr<ID3D12Device5> dev;
        for (UINT i=0;;++i) {
            ComPtr<IDXGIAdapter1> adapter;
            if (factory->EnumAdapters1(i,&adapter)==DXGI_ERROR_NOT_FOUND) break;
            DXGI_ADAPTER_DESC1 info{};
            ck(adapter->GetDesc1(&info),"Adapter description");
            if (info.Flags&DXGI_ADAPTER_FLAG_SOFTWARE) continue;
            if (FAILED(D3D12CreateDevice(adapter.Get(),D3D_FEATURE_LEVEL_12_0,IID_PPV_ARGS(&dev)))) continue;
            D3D12_FEATURE_DATA_D3D12_OPTIONS5 options{};
            if (SUCCEEDED(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5,&options,sizeof(options))) &&
                options.RaytracingTier>=D3D12_RAYTRACING_TIER_1_1) {
                printf("Native DXR 1.1: %ls\n",info.Description);
                break;
            }
            dev.Reset();
        }
        must(bool(dev),"DXR 1.1 unavailable");
        ComPtr<ID3D12CommandQueue> queue;
        D3D12_COMMAND_QUEUE_DESC q{};
        ck(dev->CreateCommandQueue(&q,IID_PPV_ARGS(&queue)),"Queue");
        ComPtr<ID3D12CommandAllocator> allocator;
        ck(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,IID_PPV_ARGS(&allocator)),"Allocator");
        ComPtr<ID3D12GraphicsCommandList4> cmd;
        ck(dev->CreateCommandList(0,D3D12_COMMAND_LIST_TYPE_DIRECT,allocator.Get(),nullptr,IID_PPV_ARGS(&cmd)),"Command list");
        std::vector<R> resources;
        auto make=[&](UINT64 size,D3D12_HEAP_TYPE heap,D3D12_RESOURCE_STATES state,
                      D3D12_RESOURCE_FLAGS flags=D3D12_RESOURCE_FLAG_NONE) {
            auto desc=buffer(size);
            desc.Flags=flags;
            D3D12_HEAP_PROPERTIES props{};
            props.Type=heap;
            R resource;
            ck(dev->CreateCommittedResource(&props,D3D12_HEAP_FLAG_NONE,&desc,state,nullptr,IID_PPV_ARGS(&resource)),"Buffer");
            resources.push_back(resource);
            return resource;
        };
        auto upload=[&](const void *data,size_t bytes) {
            auto r=make(bytes,D3D12_HEAP_TYPE_UPLOAD,D3D12_RESOURCE_STATE_GENERIC_READ);
            void *memory;
            ck(r->Map(0,nullptr,&memory),"Upload map");
            std::memcpy(memory,data,bytes);
            r->Unmap(0,nullptr);
            return r;
        };
        auto build=[&](D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS input) {
            D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO info{};
            dev->GetRaytracingAccelerationStructurePrebuildInfo(&input,&info);
            must(info.ResultDataMaxSizeInBytes!=0,"Acceleration allocation size");
            auto output=make(info.ResultDataMaxSizeInBytes,D3D12_HEAP_TYPE_DEFAULT,
                D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE,D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
            auto scratch=make(info.ScratchDataSizeInBytes,D3D12_HEAP_TYPE_DEFAULT,
                D3D12_RESOURCE_STATE_UNORDERED_ACCESS,D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
            D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC desc{};
            desc.Inputs=input; desc.DestAccelerationStructureData=output->GetGPUVirtualAddress();
            desc.ScratchAccelerationStructureData=scratch->GetGPUVirtualAddress();
            cmd->BuildRaytracingAccelerationStructure(&desc,0,nullptr);
            D3D12_RESOURCE_BARRIER barrier{};
            barrier.Type=D3D12_RESOURCE_BARRIER_TYPE_UAV; barrier.UAV.pResource=output.Get();
            cmd->ResourceBarrier(1,&barrier);
            return output;
        };
        D3D12_ROOT_PARAMETER params[3]{};
        params[0].ParameterType=D3D12_ROOT_PARAMETER_TYPE_SRV;
        params[1].ParameterType=D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        params[1].Constants={0,0,8};
        params[2].ParameterType=D3D12_ROOT_PARAMETER_TYPE_UAV;
        D3D12_ROOT_SIGNATURE_DESC spec{3,params,0,nullptr,D3D12_ROOT_SIGNATURE_FLAG_NONE};
        ComPtr<ID3DBlob> root,error;
        ck(D3D12SerializeRootSignature(&spec,D3D_ROOT_SIGNATURE_VERSION_1,&root,&error),"Root signature serialization");
        ComPtr<ID3D12RootSignature> signature;
        ck(dev->CreateRootSignature(0,root->GetBufferPointer(),root->GetBufferSize(),IID_PPV_ARGS(&signature)),"Root signature");
        auto shader=read(argv[1]);
        D3D12_COMPUTE_PIPELINE_STATE_DESC pipelineSpec{};
        pipelineSpec.pRootSignature=signature.Get();
        pipelineSpec.CS={shader.data(),shader.size()};
        ComPtr<ID3D12PipelineState> pipeline;
        ck(dev->CreateComputePipelineState(&pipelineSpec,IID_PPV_ARGS(&pipeline)),"Ray query pipeline");

        const UINT bytes=UINT(cases.size()*surface::variantCount*sizeof(surface::Hit));
        auto readback=make(bytes,D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);
        UINT offset=0;
        for (const auto &item : cases) {
            for (const auto variant : surface::variants) {
                std::array<D3D12_RAYTRACING_INSTANCE_DESC,2> instances{};
                for (unsigned i=0;i<variant.count;++i) {
                    const unsigned id=variant.first^i;
                    const auto points=surface::triangle(item,id,variant.separated);
                    auto vertices=upload(points.data(),sizeof(points));
                    D3D12_RAYTRACING_GEOMETRY_DESC primitive{};
                    primitive.Type=D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;
                    primitive.Flags=D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE;
                    primitive.Triangles.VertexFormat=DXGI_FORMAT_R32G32B32_FLOAT;
                    primitive.Triangles.VertexCount=3;
                    primitive.Triangles.VertexBuffer={vertices->GetGPUVirtualAddress(),12};
                    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS bottom{};
                    bottom.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
                    bottom.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;
                    bottom.NumDescs=1; bottom.pGeometryDescs=&primitive;
                    auto blas=build(bottom);
                    auto &entry=instances[i];
                    entry.AccelerationStructure=blas->GetGPUVirtualAddress();
                    entry.InstanceID=item.userIDs[id];
                    entry.InstanceMask=1;
                    entry.Flags=D3D12_RAYTRACING_INSTANCE_FLAG_TRIANGLE_CULL_DISABLE;
                    for (unsigned axis=0;axis<3;++axis) entry.Transform[axis][axis]=1.f;
                }
                auto packed=upload(instances.data(),sizeof(instances));
                D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS top{};
                top.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
                top.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;
                top.NumDescs=variant.count; top.InstanceDescs=packed->GetGPUVirtualAddress();
                auto scene=build(top);

                auto out=make(sizeof(surface::Hit),D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,
                              D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
                cmd->SetPipelineState(pipeline.Get());
                cmd->SetComputeRootSignature(signature.Get());
                cmd->SetComputeRootShaderResourceView(0,scene->GetGPUVirtualAddress());
                cmd->SetComputeRoot32BitConstants(1,8,item.ray,0);
                cmd->SetComputeRootUnorderedAccessView(2,out->GetGPUVirtualAddress());
                cmd->Dispatch(1,1,1);
                D3D12_RESOURCE_BARRIER barrier{};
                barrier.Type=D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
                barrier.Transition={out.Get(),D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,
                                    D3D12_RESOURCE_STATE_UNORDERED_ACCESS,D3D12_RESOURCE_STATE_COPY_SOURCE};
                cmd->ResourceBarrier(1,&barrier);
                cmd->CopyBufferRegion(readback.Get(),offset,out.Get(),0,sizeof(surface::Hit));
                offset+=sizeof(surface::Hit);
            }
        }
        ck(cmd->Close(),"Close command list");
        ID3D12CommandList *lists[]={cmd.Get()};
        queue->ExecuteCommandLists(1,lists);
        ComPtr<ID3D12Fence> fence;
        ck(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)),"Completion fence");
        ck(queue->Signal(fence.Get(),1),"Signal fence");
        HANDLE done=CreateEventW(nullptr,FALSE,FALSE,nullptr);
        must(done,"Fence event");
        ck(fence->SetEventOnCompletion(1,done),"Notify completion");
        const DWORD wait=WaitForSingleObject(done,12000);
        CloseHandle(done);
        must(wait==WAIT_OBJECT_0 && fence->GetCompletedValue()==1,"GPU completion");
        void *data;
        ck(readback->Map(0,nullptr,&data),"Read GPU results");
        std::ofstream out(argv[3],std::ios::binary);
        out.write(static_cast<const char *>(data),bytes);
        must(bool(out),"Write DXR results");
        readback->Unmap(0,nullptr);
        return 0;
    } catch (const std::exception &e) {
        fprintf(stderr,"DXR surface precedence: %s\n",e.what());
        return 1;
    }
}
