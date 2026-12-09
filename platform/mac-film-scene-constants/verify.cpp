#include "FilmSceneConstants.hpp"
#include "../mac-film-mesh/FilmCamera.hpp"
#include <cmath>
#include <cstring>
#include <iostream>
#include <limits>
#include <stdexcept>
using namespace boo;
using namespace boo::mac;
FilmSceneConstants windowsSourceReference(const FrameContext&,const M1CameraState&,const FilmSceneOptions&);
void check(bool b,const char* text) { if(!b)throw std::runtime_error(text); }
int main() {
    const int64_t boundaries[]={0,16,31,45,82,90,100,130,140,150,195,245,275,295,301,331,335,336,348,359,360};
    size_t count=0;
    for(int64_t seconds:boundaries) for(int offset:{-1,0,1}) {
        const int64_t sample=seconds*48000+offset;
        if(sample<0 || sample>=360LL*48000)continue;
        for(auto edition:{Edition::Family,Edition::Midnight}) for(int variant=0;variant<4;++variant) {
            FrameContext f{};f.samplePosition=sample;f.edition=edition;
            f.moodIntensity=variant==0 ? -.2f : .1f*variant;f.moodPaletteAccent=.31f*variant;
            f.moodBloomStrength=.21f*variant;f.moodCutAccent=variant==3?1.3f:.15f*variant;
            f.audioReactive={.1f*variant,.18f*variant,.22f*variant,.27f*variant,.35f};
            f.reducedFlash=variant==2;f.motionScale=variant==1?.8f:1.f;
            f.qualityPreset=variant==2 ? QualityPresetId::Lite : variant==3 ? QualityPresetId::Safe : QualityPresetId::Balanced;
            f.effectsDetail=variant%3;
            FilmSceneOptions opts{};opts.width=variant%2?1920:640;opts.height=variant%2?1080:360;
            opts.canonical=variant!=3;opts.integratedTensorSubstitute=variant==1;
            if(variant==3)opts.courierLamp=std::array<float,4>{1,2,3,.75f};
            auto camera=macfilm::filmCamera(sample);
            FilmSceneResult got;std::string error;
            if(!buildFilmSceneConstants(f,camera,opts,got,error))throw std::runtime_error(error);
            const auto ref=windowsSourceReference(f,camera,opts);
            if(std::memcmp(&got.constants,&ref,sizeof(ref))!=0) {
                for(size_t i=0;i<sizeof(ref)/4;++i) {
                    uint32_t a,b;std::memcpy(&a,reinterpret_cast<const char*>(&got.constants)+i*4,4);std::memcpy(&b,reinterpret_cast<const char*>(&ref)+i*4,4);
                    if(a!=b)std::cerr << "sample="<<sample<<" variant="<<variant<<" word="<<i<<" actual="<<a<<" expected="<<b<<'\n';
                }
                throw std::runtime_error("Windows source comparison failed");
            }
            check((got.omissions & (SceneAdvancedLighting|SceneRayAndFog|SceneTemporal))==(SceneAdvancedLighting|SceneRayAndFog|SceneTemporal),"Missing omission flags");
            check(((got.omissions&SceneCourierLamp)==0)==opts.courierLamp.has_value(),"Incorrect lamp omission");
            ++count;
        }
    }
    FrameContext f{};DirectorMoodState m{};m.irisAngle=.73f;m.bloomStrength=.24f;m.lightTension=.81f;m.spectralShift=.37f;m.cutAccent=.56f;
    check(applyDirectorMood(f,m),"Valid director mood rejected");
    check(f.moodIrisAngle==m.irisAngle && f.moodIntensity==m.lightTension && f.moodPaletteAccent==m.spectralShift && f.moodBloomStrength==m.bloomStrength && f.moodCutAccent==m.cutAccent,"Mood mapping mismatch");
    FilmSceneOptions moodOptions{};moodOptions.width=640;moodOptions.height=360;
    FilmSceneResult moodScene{};std::string moodError;auto moodCamera=macfilm::filmCamera(0);
    check(buildFilmSceneConstants(f,moodCamera,moodOptions,moodScene,moodError),"Mapped mood scene failed");
    check(moodScene.constants.moodAccent==m.spectralShift && moodScene.constants.moodBloom==m.bloomStrength &&
          moodScene.constants.moodLight==m.lightTension && moodScene.constants.moodCut==m.cutAccent,"Director values did not reach Scene");
    m.cutAccent=std::numeric_limits<float>::quiet_NaN();const auto before=f;
    check(!applyDirectorMood(f,m) && f.moodCutAccent==before.moodCutAccent && f.moodIntensity==before.moodIntensity,"Invalid mood changed frame");
    FilmSceneResult out{};std::string error;FilmSceneOptions opts{};opts.width=640;opts.height=360;
    auto camera=macfilm::filmCamera(0);f.interactive.sunOverride=true;
    check(!buildFilmSceneConstants(f,camera,opts,out,error) && !error.empty() && out.constants.width==0,"Interactive override did not fail closed");
    f.interactive.sunOverride=false;camera.target[0]=camera.eye[0];camera.target[1]=camera.eye[1];camera.target[2]=camera.eye[2];
    check(!buildFilmSceneConstants(f,camera,opts,out,error) && out.constants.width==0,"Degenerate camera did not fail closed");
    std::cout << "PASS: " << count << " full 160-byte source comparisons across film/cue boundaries, editions, quality, flash and audio variants; mood mapping and invalid-input guards\n";
}
