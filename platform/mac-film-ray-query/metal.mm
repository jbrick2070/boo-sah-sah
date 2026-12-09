#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <filesystem>
#include <fstream>
#include <vector>
#include <cstdio>
#include <stdexcept>
#include <cstring>
namespace fs=std::filesystem;
void check(bool x,const char* why){if(!x)throw std::runtime_error(why?why:"Metal failure");}
using Bytes=std::vector<unsigned char>;
Bytes read(fs::path p){std::ifstream f(p,std::ios::binary|std::ios::ate);check(bool(f),p.c_str());Bytes b(f.tellg());f.seekg(0);f.read((char*)b.data(),b.size());check(bool(f),"short input");return b;}
int main(int argc,char** argv){@autoreleasepool{try{
    check(argc==4,"metal <compiled-ray-dir> <source-raster-lib> <packed-scene>");fs::path shaders=argv[1],root=argv[3];
    auto d=MTLCreateSystemDefaultDevice();auto q=[d newCommandQueue];check(d.supportsRaytracing && d.supportsRaytracingFromRender && q,"No render/compute ray tracing on this device");
    NSError* e=nil;auto lib=[&](fs::path p){auto l=[d newLibraryWithURL:[NSURL fileURLWithPath:@(p.c_str())] error:&e];check(l,e.localizedDescription.UTF8String);return l;};
    auto vs=lib(argv[2]);
    for(auto n:{"PSRay","PSRayCutout","PSRaySky"}){
        bool sky=std::strcmp(n,"PSRaySky")==0;auto pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=[vs newFunctionWithName:sky?@"VSSky":@"VSMain"];
        pd.fragmentFunction=[lib(shaders/(std::string(n)+".metallib")) newFunctionWithName:sky?@"PSSky":@"PSMain"];check(pd.vertexFunction&&pd.fragmentFunction,"Missing RT graphics stage");
        for(int j=0;j<8;j++)pd.colorAttachments[j].pixelFormat=j==1||j==7?MTLPixelFormatR32Float:j==5?MTLPixelFormatRGBA32Uint:MTLPixelFormatRGBA16Float;
        pd.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;check([d newRenderPipelineStateWithDescriptor:pd error:&e],e.localizedDescription.UTF8String);
    }
    NSDictionary* slots=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@((shaders/"slots.json").c_str())] options:0 error:&e];check(slots,"Missing ray ABI");
    auto upload=[&](const char* n){auto b=read(root/(std::string(n)+".bin"));auto buf=[d newBufferWithBytes:b.data() length:b.size() options:MTLResourceStorageModeShared];check(buf,"Buffer allocation");return buf;};
    auto verts=upload("vertices"),idx=upload("indices"),inst=upload("instances"),first=upload("offsets"),rays=upload("rays");
    check(inst.length==112 && rays.length%2048==0,"Bad packed scene or ray count");
    NSDictionary* buffers=@{@"vertices":verts,@"indices":idx,@"sceneInstances":inst,@"meshFirstIndices":first,@"inputRays":rays};
    auto texData=read(root/"slice.bin");uint32_t v[5];std::memcpy(v,texData.data(),20);auto td=[MTLTextureDescriptor new];td.textureType=MTLTextureType2DArray;td.pixelFormat=MTLPixelFormatBC7_RGBAUnorm_sRGB;
    td.width=v[0];td.height=v[1];td.arrayLength=v[2];td.mipmapLevelCount=v[3];td.usage=MTLTextureUsageShaderRead;td.storageMode=MTLStorageModeShared;auto alpha=[d newTextureWithDescriptor:td];check(alpha,"BC7 array unavailable");
    size_t off=20;for(unsigned j=0;j<v[3];j++){unsigned w=std::max(1u,v[0]>>j),h=std::max(1u,v[1]>>j),row=((w+3)/4)*16,n=row*((h+3)/4);
        check(off+n<=texData.size(),"Invalid slice");[alpha replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:j slice:v[4] withBytes:texData.data()+off bytesPerRow:row bytesPerImage:n];off+=n;}check(off==texData.size(),"Trailing slice data");
    auto sd=[MTLSamplerDescriptor new];sd.minFilter=MTLSamplerMinMagFilterLinear;sd.magFilter=MTLSamplerMinMagFilterLinear;sd.mipFilter=MTLSamplerMipFilterLinear;sd.sAddressMode=MTLSamplerAddressModeRepeat;sd.tAddressMode=MTLSamplerAddressModeRepeat;sd.maxAnisotropy=16;auto sampler=[d newSamplerStateWithDescriptor:sd];
    auto blasDesc=[MTLPrimitiveAccelerationStructureDescriptor descriptor];auto tri=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];tri.vertexBuffer=verts;tri.vertexStride=64;tri.vertexFormat=MTLAttributeFormatFloat3;tri.indexBuffer=idx;tri.indexType=MTLIndexTypeUInt32;tri.triangleCount=idx.length/12;tri.opaque=NO;blasDesc.geometryDescriptors=@[tri];
    auto build=[&](MTLAccelerationStructureDescriptor* desc){auto s=[d accelerationStructureSizesWithDescriptor:desc];auto as=[d newAccelerationStructureWithSize:s.accelerationStructureSize];auto tmp=[d newBufferWithLength:s.buildScratchBufferSize options:MTLResourceStorageModePrivate];check(as&&tmp,"AS allocation");
        auto cb=[q commandBuffer];auto enc=[cb accelerationStructureCommandEncoder];[enc buildAccelerationStructure:as descriptor:desc scratchBuffer:tmp scratchBufferOffset:0];[enc endEncoding];[cb commit];[cb waitUntilCompleted];check(cb.status==MTLCommandBufferStatusCompleted,cb.error.localizedDescription.UTF8String);return as;};
    auto blas=build(blasDesc);
    for(unsigned mask:{1u,2u}){
        MTLAccelerationStructureUserIDInstanceDescriptor idesc{};idesc.options=MTLAccelerationStructureInstanceOptionDisableTriangleCulling;idesc.mask=mask;idesc.userID=0;
        const float* matrix=(const float*)inst.contents;for(unsigned r=0;r<3;r++)for(unsigned c=0;c<4;c++)idesc.transformationMatrix.columns[c].elements[r]=matrix[r*4+c];
        auto ib=[d newBufferWithBytes:&idesc length:sizeof(idesc) options:MTLResourceStorageModeShared];auto t=[MTLInstanceAccelerationStructureDescriptor descriptor];
        t.instanceDescriptorType=MTLAccelerationStructureInstanceDescriptorTypeUserID;t.instancedAccelerationStructures=@[blas];t.instanceCount=1;t.instanceDescriptorBuffer=ib;
        auto tlas=build(t);const NSUInteger count=rays.length/32;
        for(NSString* name in @[@"CSAmbient",@"CSShadow"]){
            auto sh=lib(shaders/(std::string(name.UTF8String)+".metallib"));auto ps=[d newComputePipelineStateWithFunction:[sh newFunctionWithName:name] error:&e];check(ps,e.localizedDescription.UTF8String);
            auto out=[d newBufferWithLength:count*4 options:MTLResourceStorageModeShared];std::memset(out.contents,0xff,count*4);
            auto cb=[q commandBuffer];auto enc=[cb computeCommandEncoder];[enc setComputePipelineState:ps];[enc useResource:blas usage:MTLResourceUsageRead];
            NSDictionary* abi=slots[name];auto slot=[&](NSString* symbol){check(abi[symbol]!=nil,symbol.UTF8String);return [abi[symbol][1] unsignedIntegerValue];};
            [enc setAccelerationStructure:tlas atBufferIndex:slot(@"scene")];[enc setBuffer:out offset:0 atIndex:slot(@"observed")];
            for(NSString* symbol in buffers)if(abi[symbol])[enc setBuffer:buffers[symbol] offset:0 atIndex:slot(symbol)];
            if(abi[@"anisoWrap"]){[enc setTexture:alpha atIndex:slot(@"gAlbedoAlphaTex")];[enc setSamplerState:sampler atIndex:slot(@"anisoWrap")];}
            [enc dispatchThreadgroups:MTLSizeMake(count/64,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];[enc endEncoding];[cb commit];[cb waitUntilCompleted];
            check(cb.status==MTLCommandBufferStatusCompleted,cb.error.localizedDescription.UTF8String);std::ofstream outFile(root/("metal-"+std::string(name.UTF8String)+"-"+std::to_string(mask)+".bin"),std::ios::binary);outFile.write((char*)out.contents,count*4);check(bool(outFile),"Output write");
        }
    }
    printf("%s: 3 original DXR fragment pipeline states; 2 hardware ray kernels × 2 masks on %zu source triangles\n",d.name.UTF8String,size_t(idx.length/12));return 0;
}catch(const std::exception& e){fprintf(stderr,"%s\n",e.what());return 1;}}}
