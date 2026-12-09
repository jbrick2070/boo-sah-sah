#pragma once
#include <cstdint>
namespace macfilm::glass {
enum class Assembly { None, Police, Canopy, Crystal };
inline Assembly at(float t) {
    if(t>=82 && t<90)return Assembly::Police;
    if(t>=245 && t<275)return Assembly::Canopy;
    if(t>=335.5f && t<360)return Assembly::Crystal;
    return Assembly::None;
}
inline bool matches(Assembly a,uint32_t kit,uint32_t part,uint32_t mat) {
    return (a==Assembly::Police && kit==0 && part==184 && mat==18)
        || (a==Assembly::Canopy && kit==1 && part==100 && mat==18)
        || (a==Assembly::Crystal && kit==6 && part==233 && mat==35);
}
}
