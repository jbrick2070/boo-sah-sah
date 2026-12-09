// Reuse the cross-GPU fixture's byte readers, resource descriptors and error helpers.
#define main unusedRasterDiagnosticMain
#include "mesh-d3d.cpp"
#undef main
int main(int argc,char** argv){try{
    must(argc==3,"windows <compiled shaders> <packed scene>");fs::path sh=argv[1],root=argv[2];
    ComPtr<IDXGIFactory4> factory;ck(CreateDXGIFactory1(IID_PPV_ARGS(&factory)),"factory");ComPtr<ID3D12Device5> dev;
    for(UINT i=0;;i++){ComPtr<IDXGIAdapter1> ad;if(factory->EnumAdapters1(i,&ad)==DXGI_ERROR_NOT_FOUND)break;DXGI_ADAPTER_DESC1 data{};ad->GetDesc1(&data);
      if(data.Flags&DXGI_ADAPTER_FLAG_SOFTWARE)continue;
      if(SUCCEEDED(D3D12CreateDevice(ad.Get(),D3D_FEATURE_LEVEL_12_0,IID_PPV_ARGS(&dev)))){D3D12_FEATURE_DATA_D3D12_OPTIONS5 o{};
        if(SUCCEEDED(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5,&o,sizeof(o))) && o.RaytracingTier>=D3D12_RAYTRACING_TIER_1_1){printf("Native DXR 1.1: %ls\n",data.Description);break;}dev.Reset();}}
    must(bool(dev),"DXR 1.1 unavailable");ComPtr<ID3D12CommandQueue> queue;D3D12_COMMAND_QUEUE_DESC q{};ck(dev->CreateCommandQueue(&q,IID_PPV_ARGS(&queue)),"queue");
    ComPtr<ID3D12CommandAllocator> alloc;ck(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,IID_PPV_ARGS(&alloc)),"alloc");
    ComPtr<ID3D12GraphicsCommandList4> cmd;ck(dev->CreateCommandList(0,D3D12_COMMAND_LIST_TYPE_DIRECT,alloc.Get(),nullptr,IID_PPV_ARGS(&cmd)),"command list");
    std::vector<R> retained;
    auto make=[&](D3D12_RESOURCE_DESC desc,D3D12_HEAP_TYPE heap,D3D12_RESOURCE_STATES st){D3D12_HEAP_PROPERTIES hp{};hp.Type=heap;R r;
        ck(dev->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&desc,st,nullptr,IID_PPV_ARGS(&r)),"resource");retained.push_back(r);return r;};
    auto upload=[&](const void*p,size_t n){auto r=make(buffer(n),D3D12_HEAP_TYPE_UPLOAD,D3D12_RESOURCE_STATE_GENERIC_READ);void* v;ck(r->Map(0,nullptr,&v),"upload");memcpy(v,p,n);r->Unmap(0,nullptr);return r;};
    auto gpu=[&](const char* name){auto bytes=read(root/(std::string(name)+".bin"));return upload(bytes.data(),bytes.size());};
    auto vb=gpu("vertices"),ib=gpu("indices"),inst=gpu("instances"),offsets=gpu("offsets"),rays=gpu("rays");auto instance=read(root/"instances.bin");
    auto transition=[&](R r,D3D12_RESOURCE_STATES a,D3D12_RESOURCE_STATES b){D3D12_RESOURCE_BARRIER bar{};bar.Type=D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;bar.Transition={r.Get(),D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,a,b};cmd->ResourceBarrier(1,&bar);};
    auto ub=[&](UINT64 n,D3D12_RESOURCE_STATES st){auto desc=buffer(n);desc.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;return make(desc,D3D12_HEAP_TYPE_DEFAULT,st);};
    auto build=[&](D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS inputs){
        D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO info{};dev->GetRaytracingAccelerationStructurePrebuildInfo(&inputs,&info);must(info.ResultDataMaxSizeInBytes>0,"AS size");
        auto a=ub(info.ResultDataMaxSizeInBytes,D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE),s=ub(info.ScratchDataSizeInBytes,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
        D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC b{};b.Inputs=inputs;b.DestAccelerationStructureData=a->GetGPUVirtualAddress();b.ScratchAccelerationStructureData=s->GetGPUVirtualAddress();
        cmd->BuildRaytracingAccelerationStructure(&b,0,nullptr);D3D12_RESOURCE_BARRIER bar{};bar.Type=D3D12_RESOURCE_BARRIER_TYPE_UAV;bar.UAV.pResource=a.Get();cmd->ResourceBarrier(1,&bar);return a;};
    D3D12_RAYTRACING_GEOMETRY_DESC g{};g.Type=D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;g.Flags=D3D12_RAYTRACING_GEOMETRY_FLAG_NONE;
    g.Triangles.VertexBuffer={vb->GetGPUVirtualAddress(),64};g.Triangles.VertexFormat=DXGI_FORMAT_R32G32B32_FLOAT;g.Triangles.VertexCount=UINT(vb->GetDesc().Width/64);
    g.Triangles.IndexBuffer=ib->GetGPUVirtualAddress();g.Triangles.IndexFormat=DXGI_FORMAT_R32_UINT;g.Triangles.IndexCount=UINT(ib->GetDesc().Width/4);
    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS bottom{};bottom.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;bottom.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;bottom.NumDescs=1;bottom.pGeometryDescs=&g;auto blas=build(bottom);
    D3D12_DESCRIPTOR_HEAP_DESC hd{};hd.Type=D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;hd.NumDescriptors=1;hd.Flags=D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
    ComPtr<ID3D12DescriptorHeap> heap;ck(dev->CreateDescriptorHeap(&hd,IID_PPV_ARGS(&heap)),"descriptor heap");
    auto packed=read(root/"slice.bin");UINT w=word(packed,0),h=word(packed,1),arr=word(packed,2),mips=word(packed,3),mat=word(packed,4);
    auto td=texture(DXGI_FORMAT_BC7_UNORM_SRGB,w,h,arr,mips);auto tex=make(td,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_COPY_DEST);
    std::vector<D3D12_PLACED_SUBRESOURCE_FOOTPRINT> fp(mips);std::vector<UINT> rows(mips);std::vector<UINT64> rb(mips);UINT64 total;
    dev->GetCopyableFootprints(&td,mat*mips,mips,0,fp.data(),rows.data(),rb.data(),&total);Bytes block(size_t(total),0);size_t off=20;
    for(UINT j=0;j<mips;j++)for(UINT y=0;y<rows[j];y++){must(off+rb[j]<=packed.size(),"BC7 mip bounds");memcpy(block.data()+fp[j].Offset+y*fp[j].Footprint.RowPitch,packed.data()+off,rb[j]);off+=rb[j];}must(off==packed.size(),"BC7 slice length");
    auto uploadTex=upload(block.data(),block.size());for(UINT j=0;j<mips;j++){D3D12_TEXTURE_COPY_LOCATION from{},to{};from.pResource=uploadTex.Get();from.Type=D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;from.PlacedFootprint=fp[j];
        to.pResource=tex.Get();to.Type=D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;to.SubresourceIndex=mat*mips+j;cmd->CopyTextureRegion(&to,0,0,0,&from,nullptr);}
    transition(tex,D3D12_RESOURCE_STATE_COPY_DEST,D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    D3D12_SHADER_RESOURCE_VIEW_DESC srv{};srv.Format=td.Format;srv.ViewDimension=D3D12_SRV_DIMENSION_TEXTURE2DARRAY;srv.Shader4ComponentMapping=D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;srv.Texture2DArray.ArraySize=arr;srv.Texture2DArray.MipLevels=mips;dev->CreateShaderResourceView(tex.Get(),&srv,heap->GetCPUDescriptorHandleForHeapStart());
    D3D12_ROOT_PARAMETER params[8]{};const UINT regs[]={0,1,2,8,9,0,0};for(UINT i=0;i<7;i++){
        params[i].ParameterType=i==6?D3D12_ROOT_PARAMETER_TYPE_UAV:D3D12_ROOT_PARAMETER_TYPE_SRV;params[i].Descriptor={regs[i],i>=5?2u:0u};}
    D3D12_DESCRIPTOR_RANGE range{D3D12_DESCRIPTOR_RANGE_TYPE_SRV,1,4,0,0};params[7].ParameterType=D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;params[7].DescriptorTable={1,&range};
    D3D12_STATIC_SAMPLER_DESC sample{};sample.Filter=D3D12_FILTER_ANISOTROPIC;sample.AddressU=sample.AddressV=sample.AddressW=D3D12_TEXTURE_ADDRESS_MODE_WRAP;sample.MaxAnisotropy=16;sample.ComparisonFunc=D3D12_COMPARISON_FUNC_ALWAYS;sample.MaxLOD=D3D12_FLOAT32_MAX;sample.ShaderRegister=1;
    D3D12_ROOT_SIGNATURE_DESC rs{8,params,1,&sample,D3D12_ROOT_SIGNATURE_FLAG_NONE};ComPtr<ID3DBlob> rsBlob,err;ck(D3D12SerializeRootSignature(&rs,D3D_ROOT_SIGNATURE_VERSION_1,&rsBlob,&err),"serialize");
    ComPtr<ID3D12RootSignature> sig;ck(dev->CreateRootSignature(0,rsBlob->GetBufferPointer(),rsBlob->GetBufferSize(),IID_PPV_ARGS(&sig)),"root");
    ID3D12DescriptorHeap* heaps[]={heap.Get()};cmd->SetDescriptorHeaps(1,heaps);cmd->SetComputeRootSignature(sig.Get());
    UINT64 n=rays->GetDesc().Width/32;must(n>0 && n%64==0,"Invalid ray count");
    std::vector<std::pair<std::string,R>> reads;std::vector<ComPtr<ID3D12PipelineState>> pipes;
    for(UINT mask:{1u,2u}){
        D3D12_RAYTRACING_INSTANCE_DESC id{};memcpy(id.Transform,instance.data(),48);id.InstanceMask=mask;id.InstanceID=0;id.Flags=D3D12_RAYTRACING_INSTANCE_FLAG_TRIANGLE_CULL_DISABLE;id.AccelerationStructure=blas->GetGPUVirtualAddress();auto idbuf=upload(&id,sizeof(id));
        D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS top{};top.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;top.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;top.NumDescs=1;top.InstanceDescs=idbuf->GetGPUVirtualAddress();auto tlas=build(top);
        R input[]={vb,ib,tlas,inst,offsets,rays};for(UINT i=0;i<6;i++)cmd->SetComputeRootShaderResourceView(i,input[i]->GetGPUVirtualAddress());cmd->SetComputeRootDescriptorTable(7,heap->GetGPUDescriptorHandleForHeapStart());
        for(std::string name:{"CSAmbient","CSShadow"}){
            auto b=read(sh/(name+".dxil"));D3D12_COMPUTE_PIPELINE_STATE_DESC pd{};pd.pRootSignature=sig.Get();pd.CS={b.data(),b.size()};ComPtr<ID3D12PipelineState> ps;ck(dev->CreateComputePipelineState(&pd,IID_PPV_ARGS(&ps)),"DXR compute pipeline");pipes.push_back(ps);
            auto out=ub(n*4,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);cmd->SetPipelineState(ps.Get());cmd->SetComputeRootUnorderedAccessView(6,out->GetGPUVirtualAddress());cmd->Dispatch(UINT(n/64),1,1);
            transition(out,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,D3D12_RESOURCE_STATE_COPY_SOURCE);auto rbuff=make(buffer(n*4),D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);cmd->CopyBufferRegion(rbuff.Get(),0,out.Get(),0,n*4);reads.push_back({"d3d-"+name+"-"+std::to_string(mask)+".bin",rbuff});
        }
    }
    ck(cmd->Close(),"close");ID3D12CommandList* lists[]={cmd.Get()};queue->ExecuteCommandLists(1,lists);ComPtr<ID3D12Fence> fence;ck(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)),"fence");
    ck(queue->Signal(fence.Get(),1),"signal");auto ev=CreateEventW(nullptr,FALSE,FALSE,nullptr);must(ev,"event");ck(fence->SetEventOnCompletion(1,ev),"event fence");must(WaitForSingleObject(ev,60000)==WAIT_OBJECT_0 && fence->GetCompletedValue()==1,"GPU completion");CloseHandle(ev);
    for(auto& [file,r]:reads){void* data;ck(r->Map(0,nullptr,&data),"read");std::ofstream f(root/file,std::ios::binary);f.write((char*)data,n*4);must(bool(f),"output");r->Unmap(0,nullptr);}return 0;
}catch(const std::exception& e){fprintf(stderr,"DXR fixture: %s\n",e.what());return 1;}}
