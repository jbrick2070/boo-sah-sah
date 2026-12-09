#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;
struct FilmRay { float4 origin,direction; };
struct FilmPrimitive { uint actor,part,material; };
struct FilmHit { float distance; uint primitive,actor,part,material; };
kernel void traceFilmSnapshot(primitive_acceleration_structure geometry [[buffer(0)]],
        device const FilmRay* rays [[buffer(1)]],device FilmHit* hits [[buffer(2)]],
        device const FilmPrimitive* metadata [[buffer(3)]],uint i [[thread_position_in_grid]]) {
    ray r; r.origin=rays[i].origin.xyz; r.direction=rays[i].direction.xyz;
    r.min_distance=.001f; r.max_distance=10000.f;
    intersector<triangle_data> cast; cast.assume_geometry_type(geometry_type::triangle);
    auto h=cast.intersect(r,geometry);
    if(h.type==intersection_type::triangle) {
        FilmPrimitive p=metadata[h.primitive_id]; hits[i]=FilmHit{h.distance,h.primitive_id,p.actor,p.part,p.material};
    } else hits[i]=FilmHit{-1.f,0xffffffffu,0xffffffffu,0xffffffffu,0xffffffffu};
}
