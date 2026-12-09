#!/usr/bin/env python3
"""Compile the actual portable Scene-assignment statements from Windows source."""
import pathlib,sys
source=pathlib.Path('src/render/trilogy_renderer.cpp').read_text()
start=source.index('    SceneConstants c{};std::copy_n(camera.eye,3,c.eye)')
end=source.index('    const bool isPtBenchmark',start)
first=source[start:end]
start=source.index('    if (f.reducedFlash || f.motionScale < 0.99f)',end)
end=source.index('    const uint32_t curAov',start)
second=source[start:end]
# Scene::pad is the exact same DWORD as the shader's audioPacked field.
second=second.replace('&c.pad','&c.audioPacked')
preamble=r'''
#include "FilmSceneConstants.hpp"
#include "boo/audio_reactive.hpp"
#include "boo/last_light.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>
using namespace boo;
using SceneConstants=boo::mac::FilmSceneConstants;
static void normalize(float v[3]) {float l=std::sqrt(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]);for(int c=0;c<3;++c)v[c]/=std::max(l,1e-6f);}
static void cross(const float a[3],const float b[3],float r[3]) {r[0]=a[1]*b[2]-a[2]*b[1];r[1]=a[2]*b[0]-a[0]*b[2];r[2]=a[0]*b[1]-a[1]*b[0];}
SceneConstants windowsSourceReference(const FrameContext& f,const M1CameraState& camera,const boo::mac::FilmSceneOptions& options) {
    struct { ShowVisualMode visualMode=ShowVisualMode::FullFilm360s; } s;
    const auto& iv=f.interactive;
    const bool isM2=false, canonical=options.canonical, integratedTensorSubstitute=options.integratedTensorSubstitute, orbital=isOrbitalCutaway(s.visualMode,f);
    const float filmTime=float(double(f.samplePosition)/f.sampleRate);
    const int64_t riverSample=shanghaiRiverSample(s.visualMode,f);
    const float sceneTime=riverSample>=0 ? float(double(riverSample)/f.sampleRate) : filmTime;
    const uint32_t act=riverSample>=0 ? 0u : ((filmTime>=245.f&&filmTime<275.f)?1u:2u);
    const uint32_t width=options.width,height=options.height;
    const auto courierLamp=options.courierLamp.value_or(std::array<float,4>{});
'''
pathlib.Path(sys.argv[1]).write_text(preamble+first+second+'    return c;\n}\n')
