#pragma once

#include <cstdint>
#include <memory>

namespace boo {

class D3D12Context;

// The film camera's shutter: 1/60 s, a 180 degree shutter at 30 frames a second. The frame's own motion
// vectors are scaled to it, so the blur is the same length at any display rate.
inline constexpr double kFilmShutterSeconds = 1.0 / 60.0;
inline constexpr float kFilmMaxBlurAt1440 = 36.0f; // longest streak, in pixels of a 1440-line picture

// Motion blur on the scene's HDR picture (assets/shaders/motion_blur.hlsl), from the renderer's motion
// vectors. The textures are made on first use, so a film without it costs no memory.
class MotionBlurPass {
public:
    explicit MotionBlurPass(D3D12Context& d3d);
    ~MotionBlurPass();
    MotionBlurPass(const MotionBlurPass&) = delete;
    MotionBlurPass& operator=(const MotionBlurPass&) = delete;

    // Compiles the pipeline. Start-up calls this on a worker thread, before the first record(); without it the
    // first moving frame waits for the driver. Safe to skip, and false when the pass is unavailable.
    bool prepare();

    // Expects sceneHdr and sceneDistance in PIXEL_SHADER_RESOURCE and the motion vectors in
    // NON_PIXEL_SHADER_RESOURCE, and leaves them so. The caller restores its descriptor heap afterwards.
    // Returns false, with the picture untouched, when the pass is unavailable.
    bool record(void* commandList, void* sceneHdr, void* sceneDistance, void* motionVectors,
                uint32_t slot, float frameSeconds);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace boo
