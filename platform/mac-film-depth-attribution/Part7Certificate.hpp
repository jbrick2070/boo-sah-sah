#pragma once
#include "platform/mac-scene-evaluator/ScenePackets.hpp"
#include "platform/mac-film-mesh/TaipeiScene.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>
namespace depthproof {
// Fail closed unless the exact one-draw fallback is byte-identical to the
// source draw and its current transform. The caller owns timing and camera.
inline bool certifyPart7(const boo::Bmesh& fallback,const boo::scene::Catalog& catalog,const boo::FrameContext& frame,const boo::M1CameraState& camera,float aspect) {
 if(frame.sampleRate!=48000 || fallback.sourcePayloadCrc!=0x252bd557u)return false;
 const float t=float(double(frame.samplePosition)/frame.sampleRate);
 if(!std::isfinite(t)||!macfilm::taipeiPartActive(7,t))return false;
 const boo::BmeshSubmesh* sub=nullptr;
 for(const auto& p:fallback.submeshes)if(p.part==7){if(sub||p.material!=1)return false;sub=&p;}
 if(!sub || !sub->indexCount || uint64_t(sub->firstIndex)+sub->indexCount>fallback.indices.size())return false;
 boo::scene::Evaluation evaluation;boo::scene::EvaluationOptions opt;opt.aspect=aspect;std::string why;
 if(!boo::scene::evaluate(catalog,frame,camera,evaluation,why,opt))return false;
 const boo::scene::Packet* draw=nullptr;
 for(const auto& p:evaluation.packets)if(p.kit==2 && p.part==7){if(draw||p.material!=1||p.cutout||p.glassCandidate||!p.world)return false;draw=&p;}
 if(!draw || draw->mesh>=catalog.meshes().size())return false;
 const auto& source=catalog.meshes()[draw->mesh];
 if(source.name!="taipei_101_hero" || source.data.sourcePayloadCrc!=0x252bd557u || draw->submesh>=source.data.submeshes.size() || draw->indexCount!=sub->indexCount || uint64_t(draw->firstIndex)+draw->indexCount>source.data.indices.size())return false;
 for(uint32_t i=0;i<sub->indexCount;++i){auto a=fallback.indices[sub->firstIndex+i],b=source.data.indices[draw->firstIndex+i];
  if(a>=fallback.vertices.size()||b>=source.data.vertices.size()||std::memcmp(&fallback.vertices[a],&source.data.vertices[b],sizeof(boo::BmeshVertex)))return false;
 }
 auto placement=macfilm::taipeiPlacement(t);float pos[]{placement.x,placement.y,placement.z},rows[12];boo::writeModelTransform(rows,pos,0,0,0,placement.scale);
 for(int i=0;i<12;++i)if(!std::isfinite(rows[i])||rows[i]!=(*draw->world)[i])return false;
 return true;
}
}
