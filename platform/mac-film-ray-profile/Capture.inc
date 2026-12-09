// Test-only inclusion inside RayOverlay.mm. Capture in command order before the graph can overwrite guides.
namespace {
void writeData(const std::filesystem::path &p,const void *bytes,size_t n) {
  if(![[NSData dataWithBytesNoCopy:const_cast<void*>(bytes) length:n freeWhenDone:NO] writeToFile:@(p.c_str()) atomically:YES])throw std::runtime_error("Cannot write captured buffer");
}
void stageTexture(id<MTLCommandBuffer>cb,id<MTLTexture> t,size_t stride,const std::filesystem::path& file){
  const size_t row=t.width*stride,pitch=(row+255)&~size_t(255),h=t.height;
  auto b=[cb.device newBufferWithLength:pitch*h options:MTLResourceStorageModeShared];auto e=[cb blitCommandEncoder];
  [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(t.width,h,1) toBuffer:b destinationOffset:0 destinationBytesPerRow:pitch destinationBytesPerImage:pitch*h];[e endEncoding];
  auto f=file;[cb addCompletedHandler:^(id<MTLCommandBuffer> done){if(done.status!=MTLCommandBufferStatusCompleted)return;
    std::vector<uint8_t> packed(row*h);for(size_t i=0;i<h;i++)memcpy(packed.data()+i*row,(const uint8_t*)b.contents+i*pitch,row);writeData(f,packed.data(),packed.size());}];
}
}
