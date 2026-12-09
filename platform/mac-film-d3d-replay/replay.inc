// Exact M6 packet replay. Included in the validated D3D fixture's main().
// Build one BLAS per source geometry ID, then preserve TLAS user IDs/masks.
ComPtr<ID3D12Device5> rayDevice;ComPtr<ID3D12GraphicsCommandList4> rayCmd;
ck(dev.As(&rayDevice),"DXR device");ck(cmd.As(&rayCmd),"DXR command list");
D3D12_FEATURE_DATA_D3D12_OPTIONS5 opt{};
ck(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5,&opt,sizeof(opt)),"DXR capability");
must(opt.RaytracingTier>=D3D12_RAYTRACING_TIER_1_1,"DXR 1.1 unavailable");
must(vertexBytes.size()%64==0 && indexBytes.size()%4==0 && instanceBytes.size()%112==0 &&
     countBytes.size()%4==0 && countBytes.size()==offsetBytes.size() && maskBytes.size()==instanceBytes.size()/28,
     "Packet buffer sizes do not match original ABI");
const UINT nGeom=UINT(countBytes.size()/4),nInstances=UINT(instanceBytes.size()/112);
must(nGeom && nInstances && nInstances<=0xffffffu,"Invalid geometry or instance count");
auto makeAS=[&](const D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS &inputs){
    D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO sizes{};
    rayDevice->GetRaytracingAccelerationStructurePrebuildInfo(&inputs,&sizes);
    must(sizes.ResultDataMaxSizeInBytes && sizes.ScratchDataSizeInBytes,"AS size unavailable");
    auto make=[&](UINT64 bytes,D3D12_RESOURCE_STATES state){auto b=buffer(bytes);b.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;return resource(b,D3D12_HEAP_TYPE_DEFAULT,state);};
    auto result=make(sizes.ResultDataMaxSizeInBytes,D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE);
    auto scratch=make(sizes.ScratchDataSizeInBytes,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC build{};build.Inputs=inputs;
    build.DestAccelerationStructureData=result->GetGPUVirtualAddress();build.ScratchAccelerationStructureData=scratch->GetGPUVirtualAddress();
    rayCmd->BuildRaytracingAccelerationStructure(&build,0,nullptr);
    D3D12_RESOURCE_BARRIER barrier{};barrier.Type=D3D12_RESOURCE_BARRIER_TYPE_UAV;barrier.UAV.pResource=result.Get();cmd->ResourceBarrier(1,&barrier);
    return result;
};
std::vector<int> alphaByGeometry(nGeom,-1);
for(UINT i=0;i<nInstances;i++){
    UINT geometry=word(instanceBytes,i*28+24),material=word(instanceBytes,i*28+25),mask=word(maskBytes,i);
    must(geometry<nGeom && (mask==1 || mask==2),"Invalid geometry ID or source mask");
    UINT expected=(material==3||material==4||material==18||material==21||material==35||material==40)?2u:1u;
    must(mask==expected,"Exported mask differs from source material rule");
    int alpha=(material==29 || material==36)?1:0;
    must(alphaByGeometry[geometry]<0 || alphaByGeometry[geometry]==alpha,"One BLAS has conflicting alpha classes");
    alphaByGeometry[geometry]=alpha;
}
std::vector<R> blas(nGeom);UINT built=0;
for(UINT g=0;g<nGeom;g++)if(alphaByGeometry[g]>=0){
    UINT first=word(offsetBytes,g),count=word(countBytes,g);
    must(count && count%3==0 && uint64_t(first)+count<=indexBytes.size()/4,"Geometry range invalid");
    for(UINT j=0;j<count;++j)must(word(indexBytes,size_t(first)+j)<vertexBytes.size()/64,"Vertex index out of range");
    D3D12_RAYTRACING_GEOMETRY_DESC geo{};geo.Type=D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;
    geo.Flags=alphaByGeometry[g]?D3D12_RAYTRACING_GEOMETRY_FLAG_NONE:D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE;
    geo.Triangles.VertexBuffer={rayVertices->GetGPUVirtualAddress(),64};geo.Triangles.VertexFormat=DXGI_FORMAT_R32G32B32_FLOAT;
    geo.Triangles.VertexCount=UINT(vertexBytes.size()/64);
    geo.Triangles.IndexBuffer=rayIndices->GetGPUVirtualAddress()+UINT64(first)*4;
    geo.Triangles.IndexFormat=DXGI_FORMAT_R32_UINT;geo.Triangles.IndexCount=count;
    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS bottom{};bottom.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
    bottom.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;bottom.NumDescs=1;bottom.pGeometryDescs=&geo;
    blas[g]=makeAS(bottom);++built;
}
std::vector<D3D12_RAYTRACING_INSTANCE_DESC> descs(nInstances);
for(UINT i=0;i<nInstances;i++){
    auto &d=descs[i];UINT geometry=word(instanceBytes,i*28+24);
    std::memcpy(d.Transform,instanceBytes.data()+size_t(i)*112,48);
    for(auto &row:d.Transform)for(float x:row)must(std::isfinite(x),"Nonfinite instance transform");
    d.InstanceID=i;d.InstanceMask=word(maskBytes,i);d.Flags=D3D12_RAYTRACING_INSTANCE_FLAG_TRIANGLE_CULL_DISABLE;
    d.AccelerationStructure=blas[geometry]->GetGPUVirtualAddress();
}
Bytes descBytes(descs.size()*sizeof(descs[0]));std::memcpy(descBytes.data(),descs.data(),descBytes.size());auto descBuffer=upload(descBytes);
D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS top{};top.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
top.DescsLayout=D3D12_ELEMENTS_LAYOUT_ARRAY;top.NumDescs=nInstances;top.InstanceDescs=descBuffer->GetGPUVirtualAddress();
auto rayScene=makeAS(top);D3D12_SHADER_RESOURCE_VIEW_DESC as{};as.ViewDimension=D3D12_SRV_DIMENSION_RAYTRACING_ACCELERATION_STRUCTURE;
as.Shader4ComponentMapping=D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;as.RaytracingAccelerationStructure.Location=rayScene->GetGPUVirtualAddress();
dev->CreateShaderResourceView(nullptr,&as,handle(srv,2));
const auto scene=read("scene.bin"),kit=read("kit.bin"),draws=read("draws.bin"),depth=read("depth.r32");
must(scene.size()==160 && kit.size()==16 && draws.size()%12==0 && !draws.empty() && depth.size()==size_t(W)*H*4,"Scene, draw, kit or depth size mismatch");
must(word(scene,16)==W && word(scene,17)==H && (word(scene,33)&16u),"Scene dimensions or split flag mismatch");
const bool nativePrepass=mode=="prepass";
auto depthDesc=texture(DXGI_FORMAT_D32_FLOAT,W,H,1,1,D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL);
auto dt=resource(depthDesc,D3D12_HEAP_TYPE_DEFAULT,nativePrepass?D3D12_RESOURCE_STATE_DEPTH_WRITE:D3D12_RESOURCE_STATE_COPY_DEST);
D3D12_DEPTH_STENCIL_VIEW_DESC dsvDesc{};dsvDesc.Format=DXGI_FORMAT_D32_FLOAT;dsvDesc.ViewDimension=D3D12_DSV_DIMENSION_TEXTURE2D;
auto dh=handle(dsv,0);dev->CreateDepthStencilView(dt.Get(),&dsvDesc,dh);
if(!nativePrepass){
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint{};UINT rows=0;UINT64 bytesPerRow=0,total=0;
    dev->GetCopyableFootprints(&depthDesc,0,1,0,&footprint,&rows,&bytesPerRow,&total);
    must(rows==H && bytesPerRow==W*4,"Unexpected captured depth footprint");
    auto up=resource(buffer(total),D3D12_HEAP_TYPE_UPLOAD,D3D12_RESOURCE_STATE_GENERIC_READ);uint8_t* dst=nullptr;
    ck(up->Map(0,nullptr,(void**)&dst),"depth upload map");
    for(UINT y=0;y<H;++y)std::memcpy(dst+footprint.Offset+size_t(y)*footprint.Footprint.RowPitch,depth.data()+size_t(y)*W*4,W*4);
    up->Unmap(0,nullptr);D3D12_TEXTURE_COPY_LOCATION from{},to{};from.pResource=up.Get();from.Type=D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;from.PlacedFootprint=footprint;
    to.pResource=dt.Get();to.Type=D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;cmd->CopyTextureRegion(&to,0,0,0,&from,nullptr);
    transition(dt,D3D12_RESOURCE_STATE_COPY_DEST,D3D12_RESOURCE_STATE_DEPTH_READ);
}else cmd->ClearDepthStencilView(dh,D3D12_CLEAR_FLAG_DEPTH,1,0,0,nullptr);
R outs[8];D3D12_CPU_DESCRIPTOR_HANDLE rt[8];
uint32_t sentinel;float farValue=600000.f;std::memcpy(&sentinel,&farValue,4);
must(uint32_t(float(sentinel))==sentinel,"UINT RTV clear sentinel is not exactly representable");
for(UINT j=0;j<8;++j){
    auto d=texture(pd.RTVFormats[j],W,H,1,1,D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    outs[j]=resource(d,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_RENDER_TARGET);rt[j]=handle(rtv,j);dev->CreateRenderTargetView(outs[j].Get(),nullptr,rt[j]);
    float zero[4]={0,0,0,j==5?float(sentinel):0.f};cmd->ClearRenderTargetView(rt[j],zero,0,nullptr);
}
cmd->SetGraphicsRootSignature(signature.Get());auto rawHeap=srv.Get();cmd->SetDescriptorHeaps(1,&rawHeap);
cmd->SetGraphicsRootDescriptorTable(2,srv->GetGPUDescriptorHandleForHeapStart());cmd->SetGraphicsRootUnorderedAccessView(3,counter->GetGPUVirtualAddress());
cmd->SetGraphicsRoot32BitConstants(0,40,scene.data(),0);
D3D12_VIEWPORT vp{0,0,float(W),float(H),0,1};D3D12_RECT rect{0,0,W,H};cmd->RSSetViewports(1,&vp);cmd->RSSetScissorRects(1,&rect);
cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
auto drawAll=[&](){
    for(size_t i=0;i<draws.size()/12;i++){
        UINT first=word(draws,3*i),count=word(draws,3*i+1),indices=word(draws,3*i+2);
        must(count && indices && indices%3==0 && uint64_t(first)+count<=nInstances,"Sparse draw range invalid");
        UINT geometry=word(instanceBytes,size_t(first)*28+24);
        must(word(countBytes,geometry)==indices,"Sparse draw index count mismatched");
        for(UINT j=0;j<count;j++)must(word(instanceBytes,size_t(first+j)*28+24)==geometry,"Sparse draw mixes geometry");
        struct Draw{float kit[4];UINT base;} d{};std::memcpy(d.kit,kit.data(),16);d.base=first;
        cmd->SetGraphicsRoot32BitConstants(1,5,&d,0);cmd->DrawInstanced(indices,count,0,0);
    }
};
ComPtr<ID3D12PipelineState> replayPrepass;
if(nativePrepass){
    auto pre=pd;pre.PS={};pre.NumRenderTargets=0;for(auto &f:pre.RTVFormats)f=DXGI_FORMAT_UNKNOWN;
    pre.DepthStencilState.DepthWriteMask=D3D12_DEPTH_WRITE_MASK_ALL;pre.DepthStencilState.DepthFunc=D3D12_COMPARISON_FUNC_LESS_EQUAL;
    ck(dev->CreateGraphicsPipelineState(&pre,IID_PPV_ARGS(&replayPrepass)),"Native prepass PSO");
    cmd->OMSetRenderTargets(0,nullptr,FALSE,&dh);cmd->SetPipelineState(replayPrepass.Get());drawAll();
    transition(dt,D3D12_RESOURCE_STATE_DEPTH_WRITE,D3D12_RESOURCE_STATE_DEPTH_READ);
}
dsvDesc.Flags=D3D12_DSV_FLAG_READ_ONLY_DEPTH;auto dhRead=handle(dsv,1);dev->CreateDepthStencilView(dt.Get(),&dsvDesc,dhRead);
cmd->OMSetRenderTargets(8,rt,FALSE,&dhRead);cmd->SetPipelineState(pipeline.Get());drawAll();
std::vector<R> reads;std::vector<D3D12_PLACED_SUBRESOURCE_FOOTPRINT> fps;const UINT slots[]={0,2,3,4,5,8};
for(UINT i:slots){
    auto source=i==8?dt:outs[i];transition(source,i==8?D3D12_RESOURCE_STATE_DEPTH_READ:D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_COPY_SOURCE);
    auto d=source->GetDesc();D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};UINT64 total=0;dev->GetCopyableFootprints(&d,0,1,0,&fp,nullptr,nullptr,&total);
    auto dest=resource(buffer(total),D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);D3D12_TEXTURE_COPY_LOCATION from{},to{};
    from.pResource=source.Get();from.Type=D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;to.pResource=dest.Get();to.Type=D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;to.PlacedFootprint=fp;
    cmd->CopyTextureRegion(&to,0,0,0,&from,nullptr);reads.push_back(dest);fps.push_back(fp);
}
transition(counter,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,D3D12_RESOURCE_STATE_COPY_SOURCE);
auto countRead=resource(buffer(256),D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);cmd->CopyBufferRegion(countRead.Get(),0,counter.Get(),0,256);
ck(cmd->Close(),"close");ID3D12CommandList* lists[]={cmd.Get()};queue->ExecuteCommandLists(1,lists);
ComPtr<ID3D12Fence> fence;ck(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)),"fence");ck(queue->Signal(fence.Get(),1),"signal");
HANDLE event=CreateEventA(nullptr,FALSE,FALSE,nullptr);must(event!=nullptr,"event");ck(fence->SetEventOnCompletion(1,event),"completion");
must(WaitForSingleObject(event,60000)==WAIT_OBJECT_0,"GPU timeout");CloseHandle(event);ck(dev->GetDeviceRemovedReason(),"device completion");
for(size_t k=0;k<reads.size();++k){
    UINT slot=slots[k];uint8_t* data=nullptr;ck(reads[k]->Map(0,nullptr,(void**)&data),"readback");
    const char* prefix=nativePrepass?"prepass-d3d-":"d3d-";std::ofstream out(std::string(prefix)+std::to_string(slot)+".bin",std::ios::binary);
    size_t rowBytes=size_t(W)*(slot==5?16:slot==8?4:8);
    for(UINT y=0;y<H;++y)out.write((char*)data+fps[k].Offset+size_t(y)*fps[k].Footprint.RowPitch,rowBytes);
    must(bool(out),"save readback");reads[k]->Unmap(0,nullptr);
}
uint32_t* evidence=nullptr;ck(countRead->Map(0,nullptr,(void**)&evidence),"counter readback");
std::printf("MODE %s geometryIDs=%u builtBLAS=%u instances=%u draws=%zu verified=[%u,%u,%u]\n",nativePrepass?"native-prepass":"captured-depth-equal",nGeom,built,nInstances,draws.size()/12,evidence[0],evidence[1],evidence[2]);
countRead->Unmap(0,nullptr);return 0;
