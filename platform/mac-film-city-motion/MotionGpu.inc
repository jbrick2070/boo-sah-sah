namespace macfilm::citymotion {
inline std::unique_ptr<GpuScene> GpuScene::create(id<MTLDevice> device,std::string& error){
 error.clear();try{
  if(!device)throw std::runtime_error("City-motion Metal device unavailable");auto out=std::unique_ptr<GpuScene>(new GpuScene);out->device_=device;
  if(!Scene::create(out->source_,error))return {};
  for(size_t i=0;i<MeshCount;++i){const auto& m=out->source_.meshes()[i];std::vector<uint32_t> first;for(const auto& p:m.submeshes)first.push_back(p.firstIndex);
   auto& g=out->meshes_[i];g.vertices=[device newBufferWithBytes:m.vertices.data() length:m.vertices.size()*sizeof(boo::BmeshVertex) options:MTLResourceStorageModeShared];
   g.indices=[device newBufferWithBytes:m.indices.data() length:m.indices.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];g.first=[device newBufferWithBytes:first.data() length:first.size()*sizeof(uint32_t) options:MTLResourceStorageModeShared];
   if(!g.vertices||!g.indices||!g.first)throw std::runtime_error("City-motion geometry buffer unavailable");
  }return out;
 }catch(const std::exception& e){error=e.what();return {};}
}
inline bool GpuScene::prepare(const boo::FrameContext& frame,const boo::M1CameraState& camera,float aspect,Prepared& out,std::string& error)const{
 out={};try{
  std::vector<Packet> packets;if(!source_.evaluate(frame,camera,aspect,packets,error))return false;if(packets.empty())return true;
  std::vector<macfilm::originalcity::InstanceData> values;values.reserve(packets.size());
  for(const auto& p:packets){const auto& mesh=source_.meshes().at(p.mesh);if(p.submesh>=mesh.submeshes.size())throw std::runtime_error("City-motion submesh out of range");const auto& sub=mesh.submeshes[p.submesh];
   macfilm::originalcity::DrawConstants d{};std::copy(p.world.begin(),p.world.end(),d.rows);d.mat=sub.material;d.part=sub.part;macfilm::originalcity::InstanceData instance{};
   if(!macfilm::originalcity::fillInstanceData(d,p.submesh,0,instance))throw std::runtime_error("City-motion transform cannot be inverted");values.push_back(instance);
  }
  auto buffer=[device_ newBufferWithBytes:values.data() length:values.size()*sizeof(values[0]) options:MTLResourceStorageModeShared];if(!buffer)throw std::runtime_error("City-motion instance allocation failed");
  out.packets=std::move(packets);out.instances=buffer;error.clear();return true;
 }catch(const std::exception& e){out={};error=e.what();return false;}
}
}
