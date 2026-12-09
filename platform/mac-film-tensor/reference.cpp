#include "boo/cues.hpp"
#include <iostream>
#include <bit>
#include "source-phase.inc"
int main(int argc,char** argv) {
    if (argc!=2) return 2;
    boo::CueSheet cues; boo::ValidationReport report;
    if (!boo::loadCueSheetFromFile(argv[1],cues,report) || !boo::validateCueSheet(cues,true).valid) return 1;
    for (int64_t s : {0LL,2160000LL-1,2160000LL,4800000LL-1,4800000LL,7200000LL-1,7200000LL,9360000LL-1,9360000LL,11760000LL-1,11760000LL,13200000LL-1,13200000LL,17280000LL-1,17280000LL}) {
        const auto i=boo::findSceneIndexAtSample(cues,s);
        const auto seed=static_cast<uint32_t>(cues.scenes[i].deterministicSeed);
        std::cout << s << ' ' << seed << ' ' << sourcePhase(seed,false) << ' ' << sourcePhase(seed,true) << '\n';
    }
    for(uint32_t seed=0;seed<256;++seed)std::cout << "seed " << seed << ' ' << sourcePhase(seed,false) << ' ' << sourcePhase(seed,true) << '\n';
}
