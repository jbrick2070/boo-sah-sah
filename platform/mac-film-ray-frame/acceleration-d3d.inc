// Add the source-format BLAS/TLAS to the matched raster fixture's descriptor heap.
ComPtr<ID3D12Device5> rayDevice;ComPtr<ID3D12GraphicsCommandList4> rayCmd;ck(dev.As(&rayDevice),"DXR device");ck(cmd.As(&rayCmd),"DXR list");
D3D12_FEATURE_DATA_D3D12_OPTIONS5 rayOptions{};ck(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5,&rayOptions,sizeof(rayOptions)),"DXR options");
must(rayOptions.RaytracingTier>=D3D12_RAYTRACING_TIER_1_1,"DXR 1.1 unavailable");
auto rayVertices=upload(read("orchid-vertices.bin")),rayIndices=upload(read("orchid-indices.bin"));
auto rayCounts=read("orchid-counts.bin"),rayOffsets=read("orchid-offsets.bin"),rayInstances=read("orchid-instances.bin");
const UINT rayCount=UINT(rayCounts.size()/4);must(rayCount && rayCounts.size()==rayOffsets.size() && rayCount*112==rayInstances.size(),"Ray instance ABI");
auto buildRayAS=[&](D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS inputs){D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO sizes{};
    rayDevice->GetRaytracingAccelerationStructurePrebuildInfo(&inputs,&sizes);must(sizes.ResultDataMaxSizeInBytes>0,"AS size");
    auto allocAS=[&](UINT64 n,D3D12_RESOURCE_STATES state){auto b=buffer(n);b.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;return resource(b,D3D12_HEAP_TYPE_DEFAULT,state);};
    auto a=allocAS(sizes.ResultDataMaxSizeInBytes,D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE),s=allocAS(sizes.ScratchDataSizeInBytes,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC b{};b.Inputs=inputs;b.DestAccelerationStructureData=a->GetGPUVirtualAddress();b.ScratchAccelerationStructureData=s->GetGPUVirtualAddress();rayCmd->BuildRaytracingAccelerationStructure(&b,0,nullptr);
    D3D12_RESOURCE_BARRIER bar{};bar.Type=D3D12_RESOURCE_BARRIER_TYPE_UAV;bar.UAV.pResource=a.Get();cmd->ResourceBarrier(1,&bar);return a;};
std::vector<D3D12_RAYTRACING_INSTANCE_DESC> descs(rayCount);
for(UINT i=0;i<rayCount;i++){const auto m=word(rayInstances,i*28+25);must(word(rayInstances,i*28+24)==i,"Unexpected mesh ID");
    D3D12_RAYTRACING_GEOMETRY_DESC geo{};geo.Type=D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;geo.Flags=(m==29||m==36)?D3D12_RAYTRACING_GEOMETRY_FLAG_NONE:D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE;
    geo.Triangles.VertexBuffer={rayVertices->GetGPUVirtualAddress(),64};geo.Triangles.VertexFormat=DXGI_FORMAT_R32G32B32_FLOAT;geo.Triangles.VertexCount=UINT(rayVertices->GetDesc().Width/64);
    geo.Triangles.IndexBuffer=rayIndices->GetGPUVirtualAddress()+UINT64(word(rayOffsets,i))*4;geo.Triangles.IndexFormat=DXGI_FORMAT_R32_UINT;geo.Triangles.IndexCount=word(rayCounts,i);
    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS bot{};bot.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;bot.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;bot.NumDescs=1;bot.pGeometryDescs=&geo;auto blas=buildRayAS(bot);
    auto& id=descs[i];std::memcpy(id.Transform,rayInstances.data()+i*112,48);id.InstanceID=i;id.InstanceMask=mode=="masked"?0:(m==3||m==4||m==18||m==21||m==35||m==40?2:1);
    id.Flags=D3D12_RAYTRACING_INSTANCE_FLAG_TRIANGLE_CULL_DISABLE;id.AccelerationStructure=blas->GetGPUVirtualAddress();}
Bytes ids(descs.size()*sizeof(descs[0]));std::memcpy(ids.data(),descs.data(),ids.size());auto idbuf=upload(ids);
D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS top{};top.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;top.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;top.NumDescs=rayCount;top.InstanceDescs=idbuf->GetGPUVirtualAddress();
auto rayScene=buildRayAS(top);D3D12_SHADER_RESOURCE_VIEW_DESC asSrv{};asSrv.ViewDimension=D3D12_SRV_DIMENSION_RAYTRACING_ACCELERATION_STRUCTURE;asSrv.Shader4ComponentMapping=D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;asSrv.RaytracingAccelerationStructure.Location=rayScene->GetGPUVirtualAddress();dev->CreateShaderResourceView(nullptr,&asSrv,handle(srv,2));
