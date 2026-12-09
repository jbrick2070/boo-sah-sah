#include "boo/audio.hpp"
#include <cstdio>
#include <cstdlib>
#include <vector>
int main(int argc,char**argv){
    if(argc!=3)return 2;
    const int second=std::atoi(argv[1]),frames=std::atoi(argv[2]);
    if(second<0 || second>358 || frames<1 || frames>120)return 2;
    boo::AudioSynthesizer48k synth;
    synth.setDurationSamples(360LL*48000);
    synth.setEdition(boo::Edition::Family);synth.reset(48000LL*second-8*800,1.f);
    std::vector<float> pcm(1600);
    for(int i=0;i<frames;++i){boo::AudioBandSnapshot b{};
        if(synth.renderFrames(pcm.data(),800,false,false,1.f,&b)!=800)return 1;
        std::printf("%d,%d,%.9g,%.9g,%.9g,%.9g\n",second,i,b.rms,b.low,b.mid,b.high);}
}
