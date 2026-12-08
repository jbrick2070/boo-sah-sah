#include "SoundtrackCrossfade.hpp"
#include "boo/audio.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>

int main() {
    constexpr uint64_t oldLength=12000, newLength=10000, oldStart=oldLength-1200;
    boo::CustomAudioTrack48k oldTrack{}, newTrack{};
    oldTrack.frameCount=oldLength; newTrack.frameCount=newLength;
    oldTrack.interleavedPcm16.resize(oldLength*2); newTrack.interleavedPcm16.resize(newLength*2);
    for (uint64_t i=0;i<oldLength*2;++i) oldTrack.interleavedPcm16[i]=int16_t(std::sin(double(i)*.035)*17000);
    for (uint64_t i=0;i<newLength*2;++i) newTrack.interleavedPcm16[i]=int16_t(std::cos(double(i)*.021)*14000);
    boo::AudioSynthesizer48k original;
    original.setCustomTrack(&oldTrack);
    original.reset(oldLength-2401, 1.f);
    float warm[2]{}; original.renderFrames(warm,1,false,false,1.f);
    std::vector<float> oldSeam(1200*2);
    original.renderFrames(oldSeam.data(),1200,false,false,1.f);
    original.setCustomTrack(&newTrack); original.seekTo(0);
    std::vector<float> actual(2400*2);
    original.renderFrames(actual.data(),2400,false,false,1.f);
    float maxError=0;
    for (uint32_t i=0;i<1200;++i) for (uint32_t c=0;c<2;++c) {
        float sample=float(oldTrack.interleavedPcm16[(oldLength-2400+i)*2+c])/32768.f;
        maxError=std::max(maxError,std::fabs(oldSeam[i*2+c]-sample*macsoundtrack::seamGain(oldLength-2400+i,oldLength)));
    }
    for (uint32_t i=0;i<macsoundtrack::kCrossfadeSamples;++i) for (uint32_t c=0;c<2;++c) {
        float oldSample=float(oldTrack.interleavedPcm16[(oldStart+i)*2+c])/32768.f;
        float newSample=float(newTrack.interleavedPcm16[i*2+c])/32768.f;
        float expected=macsoundtrack::blendSample(oldSample,newSample,oldStart+i,oldLength,i,newLength,i);
        maxError=std::max(maxError,std::fabs(actual[i*2+c]-expected));
    }
    for (uint32_t i=macsoundtrack::kCrossfadeSamples;i<2400;++i) for (uint32_t c=0;c<2;++c) {
        float sample=float(newTrack.interleavedPcm16[i*2+c])/32768.f;
        maxError=std::max(maxError,std::fabs(actual[i*2+c]-sample*macsoundtrack::seamGain(i,newLength)));
    }
    if (maxError>1e-6f) { std::fprintf(stderr,"Crossfade reference mismatch %.9g\n",maxError); return 1; }
    std::printf("Crossfade math: PASS; 1200 tail + %u overlap + 1632 head frames vs original synthesizer, max absolute difference %.9g\n",macsoundtrack::kCrossfadeSamples,maxError);
}
