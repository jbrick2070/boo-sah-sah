#include "FilmSceneConstants.hpp"
#include "boo/audio_reactive.hpp"
#include "boo/last_light.hpp"
#include <algorithm>
#include <cmath>

namespace boo::mac {
namespace {
bool finite(float v) { return std::isfinite(v); }
void cross(const float a[3],const float b[3],float r[3]) {
    r[0]=a[1]*b[2]-a[2]*b[1];r[1]=a[2]*b[0]-a[0]*b[2];r[2]=a[0]*b[1]-a[1]*b[0];
}
bool normalize(float v[3]) {
    float l=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]);
    if (!finite(l) || l<=1e-6f) return false;
    for(int c=0;c<3;++c) v[c]/=l;
    return true;
}
}
bool applyDirectorMood(FrameContext& f,const DirectorMoodState& m) noexcept {
    if (!finite(m.irisAngle)||!finite(m.lightTension)||!finite(m.spectralShift)||!finite(m.bloomStrength)||!finite(m.cutAccent)) return false;
    f.moodIrisAngle=m.irisAngle; f.moodIntensity=m.lightTension; f.moodPaletteAccent=m.spectralShift;
    f.moodBloomStrength=m.bloomStrength; f.moodCutAccent=m.cutAccent; return true;
}
bool buildFilmSceneConstants(const FrameContext& f,const M1CameraState& camera,const FilmSceneOptions& opt,FilmSceneResult& out,std::string& error) {
    out={}; error.clear();
    auto fail=[&](const char* why) { error=why; return false; };
    if (f.sampleRate!=48000 || f.samplePosition<0 || f.samplePosition>=360LL*48000 || f.playbackMode!=PlaybackMode::FullFilm || !opt.width || !opt.height)
        return fail("Expected a valid full-film sample and nonzero viewport");
    const auto& iv=f.interactive;
    if (iv.exploreActive || iv.blendWeight!=0 || iv.sunOverride || iv.lampsOff || iv.accumulate || iv.aovMode!=0 || iv.renderTileEnabled)
        return fail("Interactive scene modes are not implemented by this adapter");
    if (!finite(f.motionScale)||f.effectsDetail>2 || !finite(f.moodIrisAngle)||!finite(f.moodIntensity)||!finite(f.moodPaletteAccent)||
        !finite(f.moodBloomStrength)||!finite(f.moodCutAccent)||!finite(f.audioReactive.low)||!finite(f.audioReactive.mid)||
        !finite(f.audioReactive.high)||!finite(f.audioReactive.beat)||!finite(camera.fovYRadians)||camera.fovYRadians<=0||camera.fovYRadians>=3.14159265f||
        !finite(camera.revealOpen01)||!finite(camera.emissivePulse)) return fail("Nonfinite or invalid film inputs");
    for(int i=0;i<3;++i) if(!finite(camera.eye[i])||!finite(camera.target[i])||!finite(camera.up[i])) return fail("Nonfinite camera");
    if (opt.courierLamp) for(float v:*opt.courierLamp) if(!finite(v)) return fail("Nonfinite courier lamp");
    FilmSceneResult next{}; auto& c=next.constants;
    const auto mode=ShowVisualMode::FullFilm360s;
    const float filmTime=float(double(f.samplePosition)/f.sampleRate);
    const int64_t riverSample=shanghaiRiverSample(mode,f);
    const float sceneTime=riverSample>=0 ? float(double(riverSample)/f.sampleRate) : filmTime;
    next.river=riverSample>=0; next.orbital=isOrbitalCutaway(mode,f);
    c.act=next.river ? 0u : (filmTime>=245.f && filmTime<275.f ? 1u : 2u);
    std::copy_n(camera.eye,3,c.eye); c.fov=camera.fovYRadians; c.aspect=float(opt.width)/float(opt.height);
    for(int i=0;i<3;++i)c.forward[i]=camera.target[i]-camera.eye[i];
    if(!normalize(c.forward))return fail("Degenerate camera forward vector");
    cross(camera.up,c.forward,c.right); if(!normalize(c.right))return fail("Degenerate camera up vector");
    cross(c.forward,c.right,c.up); c.time=sceneTime;c.reveal=camera.revealOpen01;c.width=opt.width;c.height=opt.height;c.canonical=opt.canonical?1u:0u;
    if(next.river) {
        c.day=c.act==1 ? 1-std::clamp((c.time-72)/32,0.0f,1.0f) : 0;
    } else {
        auto sm=[](float v){v=std::clamp(v,0.f,1.f);return v*v*v*(v*(v*6.f-15.f)+10.f);};
        c.day=c.time>=335.5f ? 0.84f*sm((c.time-335.5f)/12.5f) : 0;
        if(c.time<float(kLastLightEnd))c.day=lastLightDaylight(c.time);
        const bool hijack=c.time>=245.f && c.time<275.f;
        c.showFlags=1u | (f.edition==Edition::Midnight?2u:0u) | (std::min(camera.shotIndex,7u)<<2u);
        if(next.orbital)c.showFlags|=128u;
        if(filmTime<45.f || hijack || isCrownOrbitWindow(mode,filmTime))c.showFlags|=64u;
        if(filmTime>=150.f && filmTime<195.f)c.showFlags|=32u;
        c.moodAccent=hijack?.5f:std::clamp(f.moodPaletteAccent,0.f,1.f);
        c.moodBloom=hijack?.35f:std::clamp(f.moodBloomStrength,0.f,1.f);
        c.moodLight=hijack?.35f:std::clamp(f.moodIntensity,0.f,1.f);
        c.moodCut=hijack?0.f:std::clamp(f.moodCutAccent,0.f,1.f);
    }
    c.pulse=camera.emissivePulse;
    if(opt.courierLamp)c.courierLamp=*opt.courierLamp;
    c.interFlags|=effectiveEffectsDetail(f)<<12u;
    if(f.qualityPreset==QualityPresetId::Lite)c.interFlags|=1u<<20u;
    if(opt.integratedTensorSubstitute)c.interFlags|=1u<<21u;
    if(f.reducedFlash || f.motionScale<.99f)c.interFlags|=1u<<14u;
    c.audioPacked=AudioReactiveFollower::pack(f.audioReactive);
    if(f.reducedFlash)c.audioPacked&=0x00ffffffu;
    next.omissions=SceneAdvancedLighting|SceneRayAndFog|SceneTemporal|(opt.courierLamp?0u:SceneCourierLamp);
    out=next; return true;
}
}
