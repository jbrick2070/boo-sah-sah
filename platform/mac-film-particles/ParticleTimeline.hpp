#pragma once
#include "boo/cues.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace macfilm::particles {
struct SimParams { uint32_t count, seed; float time, reveal; uint32_t mode, substeps; };
struct SceneParams { float eyeFov[4],rightAspect[4],upTime[4],forwardReveal[4]; uint32_t dimensionsFlags[4]; float pulse[4]; };
struct Frame { SimParams sim{}; SceneParams scene{}; bool drawable=false; size_t cue=0; };
static_assert(sizeof(SimParams)==24 && sizeof(SceneParams)==96);
inline Frame evaluate(const boo::CueSheet& cues,int64_t sample,uint32_t width,uint32_t height,uint32_t detail=1,uint32_t budget=100000,bool midnight=false,const boo::M1CameraState* sharedCamera=nullptr) {
    Frame out; if(cues.scenes.empty() || cues.sampleRate<=0 || sample<0 || sample>=cues.durationSamples || !width || !height) return out;
    out.cue=boo::findSceneIndexAtSample(cues,sample);
    const float t=float(double(sample)/cues.sampleRate); const auto camera=sharedCamera ? *sharedCamera : macfilm::filmCamera(sample,cues.sampleRate);
    const bool mutiny=t>=195.f && t<245.f;
    const bool river=macfilm::shanghaiActive(sample,cues.sampleRate), orbital=macfilm::orbitalActive(sample,cues.sampleRate);
    // Shenzhen's original pass renders rotor wash instead; not yet translated.
    out.drawable=!river && !orbital && !(t>=245.f && t<275.f);
    detail=std::min(detail,2u);
    const uint32_t count=mutiny?std::clamp(budget,102400u,262144u):(detail==2?std::clamp(budget,65536u,262144u):65536u);
    out.sim={count,uint32_t(cues.scenes[out.cue].deterministicSeed)^(midnight?0x9e3779b9u:0x243f6a88u),t,camera.revealOpen01,mutiny?1u:0u,16u};
    auto norm=[](float* v){float n=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]);for(int i=0;i<3;++i)v[i]/=n;};
    float f[3]{camera.target[0]-camera.eye[0],camera.target[1]-camera.eye[1],camera.target[2]-camera.eye[2]}; norm(f);
    float r[3]{camera.up[1]*f[2]-camera.up[2]*f[1],camera.up[2]*f[0]-camera.up[0]*f[2],camera.up[0]*f[1]-camera.up[1]*f[0]}; norm(r);
    const float u[3]{f[1]*r[2]-f[2]*r[1],f[2]*r[0]-f[0]*r[2],f[0]*r[1]-f[1]*r[0]};
    for(int i=0;i<3;++i){out.scene.eyeFov[i]=camera.eye[i];out.scene.rightAspect[i]=r[i];out.scene.upTime[i]=u[i];out.scene.forwardReveal[i]=f[i];}
    out.scene.eyeFov[3]=camera.fovYRadians;out.scene.rightAspect[3]=float(width)/height;out.scene.upTime[3]=t;out.scene.forwardReveal[3]=camera.revealOpen01;
    out.scene.dimensionsFlags[0]=width;out.scene.dimensionsFlags[1]=height;out.scene.dimensionsFlags[2]=(midnight?1u:0u)|(mutiny?16u:32u)|(detail<<8u);
    out.scene.pulse[0]=camera.emissivePulse;return out;
}
}
