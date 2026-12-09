 auto srv=heap(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV,512,true),rtv=heap(D3D12_DESCRIPTOR_HEAP_TYPE_RTV,512,false);
 UINT sstep=dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV), rstep=dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
 UINT si=0,ri=0,width=0,height=0;
 D3D12_DESCRIPTOR_RANGE range{D3D12_DESCRIPTOR_RANGE_TYPE_SRV,4,0,1,0};
 D3D12_ROOT_PARAMETER rp[2]{};rp[0].ParameterType=D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;rp[0].Constants={0,1,4};
 rp[1].ParameterType=D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;rp[1].DescriptorTable={1,&range};
 D3D12_ROOT_SIGNATURE_DESC rs{2,rp,0,nullptr,D3D12_ROOT_SIGNATURE_FLAG_NONE};ComPtr<ID3DBlob> blob,err;
 ck(D3D12SerializeRootSignature(&rs,D3D_ROOT_SIGNATURE_VERSION_1,&blob,&err),"root serialize");
 ComPtr<ID3D12RootSignature> sig;ck(dev->CreateRootSignature(0,blob->GetBufferPointer(),blob->GetBufferSize(),IID_PPV_ARGS(&sig)),"root create");
 auto make=[&](const char* stage,DXGI_FORMAT fmt,int mode){
   auto vs=read("VSAccum.cso"),ps=read(stage);D3D12_GRAPHICS_PIPELINE_STATE_DESC p{};p.pRootSignature=sig.Get();p.VS={vs.data(),vs.size()};p.PS={ps.data(),ps.size()};
   auto& a=p.BlendState.RenderTarget[0];a.RenderTargetWriteMask=D3D12_COLOR_WRITE_ENABLE_ALL;
   if(mode){a.BlendEnable=TRUE;a.BlendOp=a.BlendOpAlpha=D3D12_BLEND_OP_ADD;
    a.SrcBlend=mode==1?D3D12_BLEND_ONE:D3D12_BLEND_BLEND_FACTOR;a.DestBlend=mode==1?D3D12_BLEND_ONE:D3D12_BLEND_INV_BLEND_FACTOR;
    a.SrcBlendAlpha=mode==1?D3D12_BLEND_ZERO:D3D12_BLEND_BLEND_FACTOR;a.DestBlendAlpha=mode==1?D3D12_BLEND_ONE:D3D12_BLEND_INV_BLEND_FACTOR;}
   p.SampleMask=UINT_MAX;p.RasterizerState.FillMode=D3D12_FILL_MODE_SOLID;p.RasterizerState.CullMode=D3D12_CULL_MODE_NONE;p.RasterizerState.DepthClipEnable=TRUE;
   p.PrimitiveTopologyType=D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;p.NumRenderTargets=1;p.RTVFormats[0]=fmt;p.SampleDesc.Count=1;ComPtr<ID3D12PipelineState> result;
   ck(dev->CreateGraphicsPipelineState(&p,IID_PPV_ARGS(&result)),"history pipeline");return result;};
 const auto half=DXGI_FORMAT_R16G16B16A16_FLOAT,full=DXGI_FORMAT_R32G32B32A32_FLOAT;
 auto spa=make("PSDeterministicResolve.cso",half,1),blend=make("PSAccumBlend.cso",full,2),resolve=make("PSAccumResolve.cso",half,0);
 /*UPLOAD_INPUT*/
 ID3D12DescriptorHeap* heaps[]={srv.Get()};cmd->SetDescriptorHeaps(1,heaps);cmd->SetGraphicsRootSignature(sig.Get());cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
 auto draw=[&](ID3D12PipelineState* ps,R target,std::vector<R> textures,const float factor,bool clear){
    auto c=srv->GetCPUDescriptorHandleForHeapStart();c.ptr+=SIZE_T(si)*sstep;auto g=srv->GetGPUDescriptorHandleForHeapStart();g.ptr+=UINT64(si)*sstep;
    must(si+4<=512&&ri<512,"descriptor range");si+=4;
    for(UINT i=0;i<4;i++){R t=i<textures.size()?textures[i]:nullptr;D3D12_SHADER_RESOURCE_VIEW_DESC d{};d.Format=t?t->GetDesc().Format:half;d.Shader4ComponentMapping=D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;d.ViewDimension=D3D12_SRV_DIMENSION_TEXTURE2D;d.Texture2D.MipLevels=1;dev->CreateShaderResourceView(t.Get(),&d,c);c.ptr+=sstep;}
    auto r=rtv->GetCPUDescriptorHandleForHeapStart();r.ptr+=SIZE_T(ri++)*rstep;dev->CreateRenderTargetView(target.Get(),nullptr,r);
    if(clear){float zero[4]{};cmd->ClearRenderTargetView(r,zero,0,nullptr);}
    const float f[]={factor,factor,factor,factor};cmd->OMSetBlendFactor(f);cmd->OMSetRenderTargets(1,&r,FALSE,nullptr);cmd->SetGraphicsRootDescriptorTable(1,g);cmd->SetPipelineState(ps);cmd->DrawInstanced(3,1,0,0);
 };
 std::ifstream cases("inputs/cases.txt");must(bool(cases),"cases");std::string name,route;
 UINT64 timeline,frame,view,scene;UINT mode,n,flags;float scale;R history;UINT hw=0,hh=0;
 struct Image{R r;D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp;UINT w,h;std::string name;};std::vector<Image> images;
 while(cases>>name>>route>>width>>height>>timeline>>frame>>view>>scene>>mode>>n>>scale>>flags){
    auto dir=fs::path("inputs")/name;auto hdr=uploadTexture(dir/"hdr",half);
    D3D12_VIEWPORT vp{0,0,float(width),float(height),0,1};D3D12_RECT rect{0,0,LONG(width),LONG(height)};
    cmd->RSSetViewports(1,&vp);cmd->RSSetScissorRects(1,&rect);
    struct{UINT w,h;float scale;UINT flags;} cb{width,height,scale,flags};cmd->SetGraphicsRoot32BitConstants(0,4,&cb,0);
    if(route!="A"){
     auto norm=uploadTexture(dir/"normal",half),d=uploadTexture(dir/"diffuse",half),s=uploadTexture(dir/"specular",half),m=uploadTexture(dir/"mod",DXGI_FORMAT_R32G32B32A32_UINT);
     trans(hdr,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE,D3D12_RESOURCE_STATE_RENDER_TARGET);draw(spa.Get(),hdr,{norm,d,s,m},1,false);
     trans(hdr,D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }
    if(route!="S"){
     if(!history||hw!=width||hh!=height){history=resource(texture(full,width,height,1,1,D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET),D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);hw=width;hh=height;}
     trans(history,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE,D3D12_RESOURCE_STATE_RENDER_TARGET);
     draw(blend.Get(),history,{hdr},1.f/float(std::min(n,4095u)+1u),n==0);
     trans(history,D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
     trans(hdr,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE,D3D12_RESOURCE_STATE_RENDER_TARGET);draw(resolve.Get(),hdr,{history},1,false);
     trans(hdr,D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
    }
    trans(hdr,D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE,D3D12_RESOURCE_STATE_COPY_SOURCE);
    auto td=hdr->GetDesc();D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};UINT64 size;dev->GetCopyableFootprints(&td,0,1,0,&fp,nullptr,nullptr,&size);
    auto r=resource(buffer(size),D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);D3D12_TEXTURE_COPY_LOCATION dst{},src{};
    dst.pResource=r.Get();dst.Type=D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;dst.PlacedFootprint=fp;src.pResource=hdr.Get();src.Type=D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    cmd->CopyTextureRegion(&dst,0,0,0,&src,nullptr);images.push_back({r,fp,width,height,name});
 }
 ck(cmd->Close(),"close");ID3D12CommandList* lists[]={cmd.Get()};queue->ExecuteCommandLists(1,lists);ComPtr<ID3D12Fence> fence;
 ck(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)),"fence");ck(queue->Signal(fence.Get(),1),"signal");HANDLE event=CreateEventA(nullptr,FALSE,FALSE,nullptr);
 ck(fence->SetEventOnCompletion(1,event),"event");must(WaitForSingleObject(event,30000)==WAIT_OBJECT_0,"GPU timeout");CloseHandle(event);ck(dev->GetDeviceRemovedReason(),"GPU completed");
 fs::create_directory("result");
 for(auto& i:images){uint8_t* ptr=nullptr;ck(i.r->Map(0,nullptr,(void**)&ptr),"readback");std::ofstream f(fs::path("result")/("d3d-"+i.name+".bin"),std::ios::binary);
  for(UINT y=0;y<i.h;y++)f.write((char*)ptr+i.fp.Offset+y*i.fp.Footprint.RowPitch,i.w*8);must(bool(f),"output");i.r->Unmap(0,nullptr);}
 printf("PASS D3D12 four original shaders, %zu output images, shared progressive GPU history\n",images.size());return 0;
 }catch(const std::exception& e){fprintf(stderr,"FAIL %s\n",e.what());return 1;}}
