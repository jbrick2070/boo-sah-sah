#pragma once
#include "../mac-film-live-controls/LiveControls.hpp"
#include "../mac-film-scene-constants/FilmSceneConstants.hpp"
#include <string>
namespace boo::mac {
// All methods belong to one rendering/control thread. Result is invalid when
// the presentation timeline is invalid or Scene construction fails.
class LiveScene {
public:
    struct Input {
        LiveControls::Input controls;
        FilmSceneOptions scene;
        float motionScale=1;
        QualityPresetId quality=QualityPresetId::Balanced;
        uint32_t effectsDetail=1;
    };
    enum class Status : uint32_t { Waiting=0, Ready=1, InvalidInput=2, SceneRejected=3 };
    struct Output {
        bool valid=false;
        Status status=Status::Waiting;
        LiveControls::Output controls;
        M1CameraState camera{};
        FilmSceneResult scene;
        std::string error;
    };
    LiveScene(const std::string& cuePath,const std::string& modelPath):controls_(cuePath,modelPath) {}
    void beginSeek(uint64_t sequence) { controls_.beginSeek(sequence); }
    void invalidateTiming() { controls_.invalidateTiming(); }
    Output update(const Input& input);
private:
    LiveControls controls_;
};
}
