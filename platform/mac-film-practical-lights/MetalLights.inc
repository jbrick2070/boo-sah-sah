
namespace macfilm::lights {
inline bool MetalLights::create(id<MTLDevice> device,const boo::scene::Catalog& catalog,MetalLights& out,std::string& error) {
 out={};if(!device){error="Metal device unavailable";return false;}
 boo::CityPracticalLightTable table;if(!build(catalog,table,error))return false;
 auto lights=[device newBufferWithBytes:table.lights.data() length:table.lights.size()*sizeof(boo::CityPracticalLight) options:MTLResourceStorageModeShared];
 auto cells=[device newBufferWithBytes:table.cells.data() length:table.cells.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
 if(!lights||!cells){error="Practical light buffer allocation failed";return false;}
 lights.label=@"Original city practical lights";cells.label=@"Original city light cells";
 out.lights=lights;out.cells=cells;out.counts=table.setCounts;error.clear();return true;
}
}
