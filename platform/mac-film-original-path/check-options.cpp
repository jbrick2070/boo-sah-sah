#include "PathSampling.hpp"
#include <cassert>
#include <cstring>
int main() {
    using macfilm::path::Sampling;
    boo::mac::FilmSceneConstants base{}; base.canonical=1;
    base.interFlags=(1u<<24)|(1u<<12);
    for (unsigned level=0;level<=3;level++) {
        auto scene=base; Sampling sample{level,false,0,true};
        assert(sample.apply(scene) && sample.matches(scene));
        assert((scene.interFlags&base.interFlags)==base.interFlags && scene.accumFrame==0);
        scene.interFlags^=1u<<15; assert(!sample.matches(scene));
    }
    Sampling temporal{3,true,17,false};auto scene=base;
    assert(temporal.apply(scene) && scene.accumFrame==17 && temporal.matches(scene));
    for (unsigned flag: {2u,8u,16u,32u,1u<<18,1u<<23}) {
        scene=base;scene.interFlags|=flag;auto before=scene;
        assert(!temporal.apply(scene) && std::memcmp(&before,&scene,sizeof scene)==0);
    }
    scene=base;scene.jitter[1]=0.1f;assert(!temporal.apply(scene));
    scene=base;scene.canonical=0;assert(!temporal.apply(scene));
    for(auto bad: {Sampling{4},Sampling{0,true,1},Sampling{3,false,17}}) {
        scene=base;assert(!bad.apply(scene));
    }
}
