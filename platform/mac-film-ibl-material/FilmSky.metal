#include <metal_stdlib>
using namespace metal;

// Tables copied from assets/shaders/m2_mesh.hlsl; the verifier reads the
// source tables independently to detect drift.
constant float kSkySunElev[10] = { -6.5, -4.5, -3.0, -1.5, 0.0, 2.0, 5.0, 11.0, 25.0, 60.0 };
constant float3 kSkyAmbUp[10] = {
    float3(0.0582, 0.08392, 0.1746),
    float3(0.08222, 0.1077, 0.2147),
    float3(0.1125, 0.1319, 0.2317),
    float3(0.1332, 0.1534, 0.2352),
    float3(0.1414, 0.1715, 0.2389),
    float3(0.1311, 0.1864, 0.261),
    float3(0.1197, 0.1929, 0.299),
    float3(0.1174, 0.2017, 0.357),
    float3(0.1343, 0.2351, 0.461),
    float3(0.1613, 0.2842, 0.5878),
};
constant float3 kSkyAmbSunward[10] = {
    float3(0.1307, 0.1202, 0.1392),
    float3(0.0973, 0.09112, 0.1161),
    float3(0.09068, 0.08407, 0.102),
    float3(0.08948, 0.08193, 0.09058),
    float3(0.1026, 0.08931, 0.08682),
    float3(0.1039, 0.1034, 0.09632),
    float3(0.0989, 0.1151, 0.1202),
    float3(0.09427, 0.1245, 0.1568),
    float3(0.09062, 0.134, 0.204),
    float3(0.07912, 0.1278, 0.2234),
};
constant float3 kSkyAmbAway[10] = {
    float3(0.004371, 0.009079, 0.02563),
    float3(0.01233, 0.01698, 0.03758),
    float3(0.02692, 0.02876, 0.04969),
    float3(0.046, 0.04414, 0.05942),
    float3(0.06257, 0.06074, 0.06753),
    float3(0.06488, 0.07691, 0.0825),
    float3(0.06111, 0.08592, 0.1041),
    float3(0.0587, 0.09107, 0.1307),
    float3(0.06155, 0.09958, 0.1635),
    float3(0.06342, 0.1046, 0.1871),
};

struct FilmSkyInput { float4 sunOverrideDir; float time,daylight; uint act,showFlags,interFlags,padding[3]; };
struct FilmSkyOutput { float4 sunDirection,up,away,sunward,grade; float night,knotFraction,elevation; uint knot; };
float filmSmooth(float a,float b,float x) { float t=clamp((x-a)/(b-a),0.f,1.f); return t*t*(3.f-2.f*t); }
float3 filmSourceNorm(float3 v) { return v*rsqrt(max(dot(v,v),1e-10f)); }
FilmSkyOutput filmEvaluateSourceSky(FilmSkyInput s) {
    bool overridden=(s.interFlags&1u)!=0u;
    bool dusk=(s.showFlags&65u)==65u && s.act==2u && s.time<45.f && !overridden;
    float3 sun;
    if(overridden) sun=filmSourceNorm(s.sunOverrideDir.xyz);
    else {
        float e=-6.5f;
        if(dusk) e=mix(11.f,-5.f,filmSmooth(14.f,30.f,s.time))-1.5f*filmSmooth(30.f,44.f,s.time);
        else if(s.daylight>0.f) e=mix(-6.5f,30.f,pow(saturate(s.daylight),1.6f));
        float r=e*(M_PI_F/180.f);
        sun=s.act==1u ? filmSourceNorm(float3(-.48f*cos(r),.865f*sin(r),.72f*cos(r))) : filmSourceNorm(float3(-.92f*cos(r),sin(r),-.38f*cos(r)));
    }
    float elevation=asin(clamp(sun.y,-1.f,1.f))*(180.f/M_PI_F); uint lo=0; float f=0.f;
    for(uint i=0;i+1u<10u;++i) if(elevation>=kSkySunElev[i]) {lo=i; f=saturate((elevation-kSkySunElev[i])/(kSkySunElev[i+1u]-kSkySunElev[i]));}
    float golden=filmSmooth(-4.f,1.f,elevation)*(1.f-filmSmooth(10.f,35.f,elevation));
    float3 grade=mix(float3(1.f),float3(1.13f,.98f,.80f),golden);
    float night=overridden ? 1.f-filmSmooth(-.10f,.30f,sun.y) : filmSmooth(.68f,.08f,s.daylight);
    return {float4(sun,0),float4(mix(kSkyAmbUp[lo],kSkyAmbUp[lo+1],f),0),
        float4(mix(kSkyAmbAway[lo],kSkyAmbAway[lo+1],f),0),float4(mix(kSkyAmbSunward[lo],kSkyAmbSunward[lo+1],f),0),
        float4(grade,0),night,f,elevation,lo};
}
kernel void filmSourceSkyInputs(device const FilmSkyInput* inputs [[buffer(0)]],
                                device FilmSkyOutput* outputs [[buffer(1)]],uint id [[thread_position_in_grid]]) {
    outputs[id]=filmEvaluateSourceSky(inputs[id]);
}
