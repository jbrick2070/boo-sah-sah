// Use the fixture's checked source BTEX loader, shader ABI structs and file utilities.
#define main unusedRasterDiagnosticMain
#include "../mac-film-shader-batch/mesh-fixture.mm"
#undef main
#include <cstring>
namespace frame {
std::vector<uint8_t> read(fs::path p){std::ifstream f(p,std::ios::binary|std::ios::ate);need(bool(f),p.c_str());std::vector<uint8_t> b(f.tellg());f.seekg(0);f.read((char*)b.data(),b.size());need(bool(f),"Read failed");return b;}
NSDictionary* json(fs::path p){NSError *e=nil;NSDictionary* d=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(p.c_str())] options:0 error:&e];need(d,e.localizedDescription.UTF8String);return d;}
}
int main(int argc,char**argv){@autoreleasepool{try{
    need(argc==7,"frame <ray lib dir> <raster lib dir> <texture assets> <packet input> <output> <opaque|cut>");fs::path ray=argv[1],raster=argv[2],assets=argv[3],pkt=argv[4],out=argv[5];
    const bool cut=std::string(argv[6])=="cut";NSString *frag=cut?@"PSRayCutout":@"PSRay";fs::create_directories(out);
    auto d=MTLCreateSystemDefaultDevice();auto q=[d newCommandQueue];need(d.supportsRaytracingFromRender && q,"Fragment ray tracing unavailable");NSError* e=nil;
    auto lib=[&](fs::path p){auto l=[d newLibraryWithURL:[NSURL fileURLWithPath:@(p.c_str())] error:&e];need(l,e.localizedDescription.UTF8String);return l;};auto vl=lib(raster/"raster.metallib");
    auto maps=frame::json(ray/"slots.json");auto vm=frame::json(raster/"metal-bindings.json");
    auto slot=[&](NSDictionary* abi,NSString* n,NSString* kind){NSArray* x=abi[n];need(x.count==2&&[x[0] isEqual:kind],"Reflected slot mismatch");return [x[1] unsignedIntegerValue];};
    auto pipeline=[&](bool sky){auto p=[MTLRenderPipelineDescriptor new];p.vertexFunction=[vl newFunctionWithName:sky?@"VSSky":@"VSMain"];
        NSString *name=sky?@"PSRaySky":frag;p.fragmentFunction=[lib(ray/(std::string(name.UTF8String)+".metallib")) newFunctionWithName:sky?@"PSSky":@"PSMain"];
        for(unsigned j=0;j<8;j++)p.colorAttachments[j].pixelFormat=j==1||j==7?MTLPixelFormatR32Float:j==5?MTLPixelFormatRGBA32Uint:MTLPixelFormatRGBA16Float;p.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
        auto ps=[d newRenderPipelineStateWithDescriptor:p error:&e];need(ps,e.localizedDescription.UTF8String);return ps;};
    auto solid=pipeline(false),sky=pipeline(true);
    auto preDesc=[MTLRenderPipelineDescriptor new];preDesc.vertexFunction=[vl newFunctionWithName:@"VSMain"];
    if(cut)preDesc.fragmentFunction=[vl newFunctionWithName:@"PSDepthCutout"];
    preDesc.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;auto prePS=[d newRenderPipelineStateWithDescriptor:preDesc error:&e];need(prePS,e.localizedDescription.UTF8String);
    auto data=[&](const char*n){return frame::read(pkt/("orchid-"+std::string(n)+".bin"));};
    auto upload=[&](const char*n){auto v=data(n);auto buf=[d newBufferWithBytes:v.data() length:v.size() options:MTLResourceStorageModeShared];need(buf,"Geometry upload failed");return buf;};
    auto verts=upload("vertices"),idx=upload("indices"),inst=upload("instances"),offs=upload("offsets");auto counts=data("counts");auto sceneBin=data("scene");
    need(sceneBin.size()==sizeof(Scene)&&inst.length/sizeof(Instance)==counts.size()/4&&offs.length==counts.size()&&counts.size()%4==0,"Packet ABI mismatch");
    Scene scene;std::memcpy(&scene,sceneBin.data(),sizeof(scene));need(scene.width==W&&scene.height==H,"Source camera viewport");scene.flags|=16; // split denoiser inputs
    const auto* instances=(const Instance*)inst.contents;auto* offsets=(const uint32_t*)offs.contents;const unsigned n=counts.size()/4;
    std::vector<uint32_t> nums(n);std::memcpy(nums.data(),counts.data(),counts.size());uint32_t zero[64]{};auto dummy=[d newBufferWithBytes:zero length:sizeof zero options:MTLResourceStorageModeShared];
    auto verified=[d newBufferWithBytes:zero length:sizeof zero options:MTLResourceStorageModeShared];
    NSDictionary* buffers=@{@"vertices":verts,@"indices":idx,@"sceneInstances":inst,@"meshFirstIndices":offs,@"gCityLights":dummy,@"gCityLightCells":dummy,@"verified":verified};
    Mapspec source[]={{"pbr_albedo_alpha.btex",@"gAlbedoAlphaTex",99,MTLPixelFormatBC7_RGBAUnorm_sRGB,MTLTextureType2DArray},{"pbr_normal.btex",@"gNormalTex",83,MTLPixelFormatBC5_RGUnorm,MTLTextureType2DArray},
        {"pbr_ormt.btex",@"gOrmtTex",98,MTLPixelFormatBC7_RGBAUnorm,MTLTextureType2DArray},{"pbr_ibl_env.btex",@"gEnvHdrTex",10,MTLPixelFormatRGBA16Float,MTLTextureType2DArray},{"city_rooms.btex",@"roomFaces",28,MTLPixelFormatRGBA8Unorm,MTLTextureType2DArray},
        {"ms_ggx_lut.btex",@"gMsGgxLut",35,MTLPixelFormatRG16Unorm,MTLTextureType2D},{"local_probes.btex",@"gLocalProbes",26,MTLPixelFormatRG11B10Float,MTLTextureTypeCubeArray}};
    auto textures=[NSMutableDictionary new];for(auto& m:source)textures[m.name]=mapTexture(d,assets,m);
    auto field=tex(d,MTLPixelFormatRGBA8Unorm,false,true);[field replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:zero bytesPerRow:4];textures[@"tensorField"]=field;
    auto samplers=[NSMutableDictionary new];for(NSString* k in @[@"anisoWrap",@"linearClamp",@"equirectSampler",@"linearWrap"]){
        auto sd=[MTLSamplerDescriptor new];sd.minFilter=sd.magFilter=MTLSamplerMinMagFilterLinear;sd.mipFilter=MTLSamplerMipFilterLinear;
        sd.sAddressMode=[k isEqual:@"linearClamp"]?MTLSamplerAddressModeClampToEdge:MTLSamplerAddressModeRepeat;
        sd.tAddressMode=([k isEqual:@"linearClamp"]||[k isEqual:@"equirectSampler"])?MTLSamplerAddressModeClampToEdge:MTLSamplerAddressModeRepeat;sd.maxAnisotropy=[k isEqual:@"anisoWrap"]?16:1;samplers[k]=[d newSamplerStateWithDescriptor:sd];}
    auto build=[&](MTLAccelerationStructureDescriptor* desc){auto s=[d accelerationStructureSizesWithDescriptor:desc];auto a=[d newAccelerationStructureWithSize:s.accelerationStructureSize];auto tmp=[d newBufferWithLength:s.buildScratchBufferSize options:MTLResourceStorageModePrivate];need(a&&tmp,"AS allocation");
        auto cb=[q commandBuffer];auto en=[cb accelerationStructureCommandEncoder];[en buildAccelerationStructure:a descriptor:desc scratchBuffer:tmp scratchBufferOffset:0];[en endEncoding];[cb commit];[cb waitUntilCompleted];need(cb.status==MTLCommandBufferStatusCompleted,cb.error.localizedDescription.UTF8String);return a;};
    auto blases=[NSMutableArray new];for(unsigned j=0;j<n;j++){need(instances[j].meshId==j&&offsets[j]+nums[j]<=idx.length/4,"Draw or triangle range");auto geo=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
        geo.vertexBuffer=verts;geo.vertexStride=64;geo.vertexFormat=MTLAttributeFormatFloat3;geo.indexBuffer=idx;geo.indexBufferOffset=offsets[j]*4;geo.indexType=MTLIndexTypeUInt32;geo.triangleCount=nums[j]/3;
        auto m=instances[j].material;geo.opaque=m!=29&&m!=36;auto bd=[MTLPrimitiveAccelerationStructureDescriptor descriptor];bd.geometryDescriptors=@[geo];[blases addObject:build(bd)];}
    for(int mode:{0,1}){
        std::vector<MTLAccelerationStructureUserIDInstanceDescriptor> desc(n);
        for(unsigned j=0;j<n;j++){auto& t=desc[j];t.accelerationStructureIndex=j;t.userID=j;t.options=MTLAccelerationStructureInstanceOptionDisableTriangleCulling;auto m=instances[j].material;
            t.mask=mode?0:(m==3||m==4||m==18||m==21||m==35||m==40?2:1);for(unsigned r=0;r<3;r++)for(unsigned c=0;c<4;c++)t.transformationMatrix.columns[c].elements[r]=instances[j].world[4*r+c];}
        auto idbuf=[d newBufferWithBytes:desc.data() length:desc.size()*sizeof(desc[0]) options:MTLResourceStorageModeShared];auto t=[MTLInstanceAccelerationStructureDescriptor descriptor];
        t.instanceDescriptorType=MTLAccelerationStructureInstanceDescriptorTypeUserID;t.instanceDescriptorBuffer=idbuf;t.instanceCount=n;t.instancedAccelerationStructures=blases;auto tlas=build(t);
        id<MTLTexture> targets[8];auto pass=[MTLRenderPassDescriptor renderPassDescriptor];for(unsigned j=0;j<8;j++){
            targets[j]=tex(d,j==1||j==7?MTLPixelFormatR32Float:j==5?MTLPixelFormatRGBA32Uint:MTLPixelFormatRGBA16Float);
            auto a=pass.colorAttachments[j];a.texture=targets[j];a.loadAction=MTLLoadActionClear;a.storeAction=MTLStoreActionStore;a.clearColor=MTLClearColorMake(0,0,0,0);}
        auto z=tex(d,MTLPixelFormatDepth32Float,true);pass.depthAttachment.texture=z;pass.depthAttachment.loadAction=MTLLoadActionClear;pass.depthAttachment.storeAction=MTLStoreActionStore;pass.depthAttachment.clearDepth=1;
        auto cb=[q commandBuffer];auto zpass=[MTLRenderPassDescriptor renderPassDescriptor];zpass.depthAttachment.texture=z;zpass.depthAttachment.loadAction=MTLLoadActionClear;zpass.depthAttachment.storeAction=MTLStoreActionStore;zpass.depthAttachment.clearDepth=1;
        auto ze=[cb renderCommandEncoderWithDescriptor:zpass];[ze setRenderPipelineState:prePS];[ze setCullMode:MTLCullModeNone];[ze setFrontFacingWinding:MTLWindingClockwise];
        auto zw=[MTLDepthStencilDescriptor new];zw.depthWriteEnabled=YES;zw.depthCompareFunction=MTLCompareFunctionLessEqual;[ze setDepthStencilState:[d newDepthStencilStateWithDescriptor:zw]];
        NSDictionary* zv=vm[@"VSMain"],*zf=vm[@"PSDepthCutout"];[ze setVertexBytes:&scene length:sizeof scene atIndex:slot(zv,@"Scene",@"buffer")];
        for(NSString* k in buffers)if(zv[k])[ze setVertexBuffer:buffers[k] offset:0 atIndex:slot(zv,k,@"buffer")];
        if(cut){[ze setFragmentBytes:&scene length:sizeof scene atIndex:slot(zf,@"Scene",@"buffer")];
            [ze setFragmentTexture:textures[@"gAlbedoAlphaTex"] atIndex:slot(zf,@"gAlbedoAlphaTex",@"texture")];
            for(NSString* k in samplers)if(zf[k])[ze setFragmentSamplerState:samplers[k] atIndex:slot(zf,k,@"sampler")];}
        for(unsigned j=0;j<n;j++){Draw dr{{18.5f,0,60,.08f},j};[ze setVertexBytes:&dr length:sizeof dr atIndex:slot(zv,@"Draw",@"buffer")];[ze drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:nums[j]];}[ze endEncoding];
        pass.depthAttachment.loadAction=MTLLoadActionLoad;
        auto en=[cb renderCommandEncoderWithDescriptor:pass];[en setCullMode:MTLCullModeNone];[en setFrontFacingWinding:MTLWindingClockwise];for(id<MTLAccelerationStructure> b in blases)[en useResource:b usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        auto depth=[&](bool background){auto dd=[MTLDepthStencilDescriptor new];dd.depthCompareFunction=background?MTLCompareFunctionLessEqual:MTLCompareFunctionEqual;dd.depthWriteEnabled=NO;return [d newDepthStencilStateWithDescriptor:dd];};
        auto bind=[&](bool background){NSDictionary* fs=maps[background?@"PSRaySky":frag],*vs=vm[background?@"VSSky":@"VSMain"];
            [en setRenderPipelineState:background?sky:solid];[en setDepthStencilState:depth(background)];
            for(NSString* k in buffers){if(vs[k])[en setVertexBuffer:buffers[k] offset:0 atIndex:slot(vs,k,@"buffer")];if(fs[k])[en setFragmentBuffer:buffers[k] offset:0 atIndex:slot(fs,k,@"buffer")];}
            if(vs[@"Scene"])[en setVertexBytes:&scene length:sizeof scene atIndex:slot(vs,@"Scene",@"buffer")];
            [en setFragmentBytes:&scene length:sizeof scene atIndex:slot(fs,@"Scene",@"buffer")];
            [en setFragmentAccelerationStructure:tlas atBufferIndex:slot(fs,@"scene",@"buffer")];
            for(NSString* k in textures)if(fs[k])[en setFragmentTexture:textures[k] atIndex:slot(fs,k,@"texture")];for(NSString* k in samplers)if(fs[k])[en setFragmentSamplerState:samplers[k] atIndex:slot(fs,k,@"sampler")];
            if(background){[en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];return;}
            for(unsigned i=0;i<n;i++){Draw dr{{18.5f,0,60,.08f},i};[en setVertexBytes:&dr length:sizeof dr atIndex:slot(vs,@"Draw",@"buffer")];[en setFragmentBytes:&dr length:sizeof dr atIndex:slot(fs,@"Draw",@"buffer")];[en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:nums[i]];}};
        bind(false);bind(true);[en endEncoding];auto depthbuf=[d newBufferWithLength:W*H*4 options:MTLResourceStorageModeShared];auto bl=[cb blitCommandEncoder];
        [bl copyFromTexture:z sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(W,H,1) toBuffer:depthbuf destinationOffset:0 destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];[bl endEncoding];
        [cb commit];[cb waitUntilCompleted];need(cb.status==MTLCommandBufferStatusCompleted,cb.error.localizedDescription.UTF8String);
        std::string prefix=mode?"masked-metal-":"metal-";for(unsigned j=0;j<8;j++){unsigned stride=j==1||j==7?4:j==5?16:8;std::vector<uint8_t> b(W*H*stride);[targets[j] getBytes:b.data() bytesPerRow:W*stride fromRegion:MTLRegionMake2D(0,0,W,H) mipmapLevel:0];save(out/(prefix+std::to_string(j)+".bin"),b.data(),b.size());}
        save(out/(prefix+"8.bin"),(const uint8_t*)depthbuf.contents,W*H*4);printf("M6 RT frame %s, %u instances, mask control %d, eight MRTs and D32\n",argv[6],n,mode);
    }return 0;
}catch(const std::exception& ex){fprintf(stderr,"%s\n",ex.what());return 1;}}}
