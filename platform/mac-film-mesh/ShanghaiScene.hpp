#pragma once
#include "FilmCamera.hpp"
#include "boo/city_modules.hpp"
#include "boo/m1_scene.hpp"
#include <algorithm>
#include <cstdint>

namespace macfilm {
// Police aircraft follows river time (film time minus 36 seconds). Generated
// cabin/rotor mesh and pose come from the shared Windows film source.
inline void shanghaiPoliceTransform(uint32_t part,float filmTime,float rows[12]) noexcept {
    const float riverTime=filmTime-36.f;
    const auto pose=boo::shanghaiPolicePose(riverTime,1.f);
    boo::writeModelTransform(rows,pose.center.data(),pose.yaw,0.f,pose.bank,1.f);
    if (part==boo::kShanghaiPoliceRotor || part==boo::kShanghaiPoliceFan) {
        const bool main=part==boo::kShanghaiPoliceRotor;
        const auto& hub=main ? boo::kShanghaiMainHub : boo::kShanghaiTailHub;
        const float spin=(main ? 12.7f : -19.1f)*riverTime;
        float local[12];
        boo::writeModelTransform(local,hub.data(),main ? spin : 0.f,main ? 0.f : spin,0.f,1.f);
        float combined[12];
        for (int row=0;row<3;++row) {
            for (int col=0;col<3;++col)
                combined[row*4+col]=rows[row*4]*local[col]+rows[row*4+1]*local[4+col]+rows[row*4+2]*local[8+col];
            combined[row*4+3]=rows[row*4]*local[3]+rows[row*4+1]*local[7]+rows[row*4+2]*local[11]+rows[row*4+3];
        }
        std::copy_n(combined,12,rows);
    }
}
}
