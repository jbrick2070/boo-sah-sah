// Includes the unmodified experimental mesh functions and the independently
// verified split-light fragment. This translation unit replaces FilmMesh.metal
// in a library that opts in to the limited ray-shadow component.
#include "../mac-shadow-material-probe/DirectAmbient.metal"

kernel void mergeFilmRayShadow(texture2d<float,access::read> original [[texture(0)]],
                               texture2d<float,access::read> ambient [[texture(1)]],
                               texture2d<float,access::read> direct [[texture(2)]],
                               texture2d<float,access::read> visibility [[texture(3)]],
                               texture2d<float,access::write> output [[texture(4)]],
                               uint2 p [[thread_position_in_grid]]) {
    if(p.x>=output.get_width() || p.y>=output.get_height()) return;
    float4 old=original.read(p), a=ambient.read(p);
    if(a.a<.5f) { output.write(old,p); return; }
    float3 value=a.rgb+visibility.read(p).r*direct.read(p).rgb;
    output.write(float4(value,old.a),p);
}
