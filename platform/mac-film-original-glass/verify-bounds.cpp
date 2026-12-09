#include "GlassSnapshotRect.hpp"
#include <array>
#include <cassert>
#include <cstdio>
#include <limits>
using macfilm::glass::Bounds;
int main(){
    constexpr unsigned w=320,h=180;
    auto test=[](const Bounds& b,std::array<unsigned,4> v,float j=0.f){
        auto a=b.rectangle(w,h,j);assert(a.left==v[0]&&a.top==v[1]&&a.right==v[2]&&a.bottom==v[3]);
    };
    const std::array<unsigned,4> full{0,0,w,h};
    const float identity[]={1,0,0,0,0,1,0,0,0,0,1,0};
    float a[]={-.5f,-.5f,2.f},b[]={.5f,.5f,2.f};
    Bounds empty;test(empty,full);
    Bounds narrow;narrow.include(a,b,identity,identity);test(narrow,{97,44,223,136});test(narrow,{117,44,243,136},.125f);
    float largeA[]={-10,-10,1},largeB[]={10,10,2};Bounds large;large.include(largeA,largeB,identity,identity);test(large,full);
    a[2]=.1f;Bounds near;near.include(a,b,identity,identity);test(near,full);
    a[2]=2;b[2]=std::numeric_limits<float>::quiet_NaN();Bounds invalid;invalid.include(a,b,identity,identity);test(invalid,full);
    narrow.requireFullCopy();test(narrow,full);std::puts("PASS source glass crop projection, padding, jitter, coverage cutoff and full-copy fallbacks");
}
