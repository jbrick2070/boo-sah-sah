#include "LiveScene.hpp"
#include <cmath>
namespace boo::mac {
LiveScene::Output LiveScene::update(const Input& i) {
    Output out{};
    // Invalid drawing configuration does not consume a timeline sample.
    if(!i.scene.width || !i.scene.height || !std::isfinite(i.motionScale) || i.motionScale<0 || i.motionScale>1 || i.effectsDetail>2 ||
       static_cast<unsigned>(i.quality)>static_cast<unsigned>(QualityPresetId::Lite)) {
        auto held=i.controls;held.timingValid=false;controls_.update(held);
        out.status=Status::InvalidInput;out.error="Invalid viewport, motion or quality";return out;
    }
    out.controls=controls_.update(i.controls);
    if(!out.controls.valid) { out.error="Waiting for a valid presentation timeline";return out; }
    auto& f=out.controls.frame;f.motionScale=i.motionScale;f.qualityPreset=i.quality;f.effectsDetail=i.effectsDetail;
    const auto mode=ShowVisualMode::FullFilm360s;
    const auto riverSample=shanghaiRiverSample(mode,f);
    out.camera=riverSample>=0 ? evaluateShanghaiRiverCamera(riverSample,f.sampleRate,f.reducedFlash,f.motionScale)
        : evaluateShowCamera(mode,f.samplePosition,f.sampleRate,f.moodIrisAngle,f.reducedFlash,f.motionScale);
    if(!buildFilmSceneConstants(f,out.camera,i.scene,out.scene,out.error)) {
        controls_.invalidateTiming();out.status=Status::SceneRejected;out.controls={};out.camera={};out.scene={};return out;
    }
    out.valid=true;out.status=Status::Ready;return out;
}
}
