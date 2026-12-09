#pragma once
#import "FilmSharedCamera.h"
#include "boo/m1_scene.hpp"
#include <cmath>
namespace macfilm::shared {
inline bool matches(const FilmSharedCameraSnapshot* s,float seconds,NSUInteger width,NSUInteger height) {
    return s && width==s->width && height==s->height && std::isfinite(seconds) &&
        std::abs(double(s->frame)/48000.0-double(seconds))<0.0001;
}
inline boo::M1CameraState camera(const FilmSharedCameraSnapshot& s) {
    boo::M1CameraState c{};for(int i=0;i<3;++i){c.eye[i]=s.camera.eye[i];c.target[i]=s.camera.target[i];c.up[i]=s.camera.up[i];}
    c.fovYRadians=s.camera.fovYRadians;c.revealOpen01=s.camera.reveal;c.emissivePulse=s.camera.pulse;c.shotIndex=s.camera.shotIndex;
    c.focusDistance=s.camera.focusDistance;c.focusWeight=s.camera.focusWeight;c.rasterFocusDistance=s.camera.rasterFocusDistance;
    c.anamorphicWeight=s.camera.anamorphicWeight;c.insert=static_cast<boo::FilmCameraInsert>(s.camera.insert);return c;
}
}
