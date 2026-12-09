#!/usr/bin/env python3
"""Add a bounded ray witness to the verified translation of the original fragment."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
SOURCE_SHA = "69d3a632445c4074ec54f454fb13393a1b0ce97b19695323ebec37b2af285c57"
FRAME = 12003200
WIDTH = 2560
HEIGHT = 1440


def replace(source, before, after):
    if source.count(before) != 1:
        raise ValueError(f"Expected unique Metal anchor: {before!r}")
    return source.replace(before, after)


def build_shader(source, pixels):
    source = replace(source, "struct type_Scene\n", """struct DiffuseTraceSample {
    uint4 originAndSeed;
    uint4 normalAndReceiver;
    uint4 primary;
    uint4 coordinatesAndVisibility;
    uint4 radianceAndQueries;
    uint4 direction;
};
struct type_Scene
""")
    source = replace(source, "bool gl_FrontFacing [[front_facing]])", """bool gl_FrontFacing [[front_facing]],
    device atomic_uint *diffuseTraceClaims [[buffer(10)]],
    device DiffuseTraceSample *diffuseTrace [[buffer(11)]])""")
    cases = "\n".join(f"                    case {x + y * WIDTH}u: tracePixel = {i}; break;" for i, (x, y) in enumerate(pixels))
    anchor = "            for (uint _60471 = 0u; _60471 < _60462;"
    source = replace(source, anchor, f"""            int tracePixel = -1;
            if (_60462 == 4u && Scene.width == {WIDTH}u && Scene.height == {HEIGHT}u) {{
                switch (_60452) {{
{cases}
                    default: break;
                }}
            }}
            if (tracePixel >= 0 && atomic_fetch_add_explicit(&diffuseTraceClaims[tracePixel], 1u, memory_order_relaxed) != 0u)
                tracePixel = -1;
""" + anchor)
    anchor = "                float _63044;\n"
    source = replace(source, anchor, """                const uint traceIndex = uint(max(tracePixel, 0)) * 4u + _60471;
                if (tracePixel >= 0) {
                    diffuseTrace[traceIndex].originAndSeed = uint4(as_type<uint3>(_60477), _60459 ^ (_60471 * 277803737u));
                    diffuseTrace[traceIndex].normalAndReceiver = uint4(as_type<uint3>(_2753), Draw.instanceBase);
                }
""" + anchor)
    anchor = "                    uint _60590 = uint(_2597.get_committed_intersection_type());"
    source = replace(source, anchor, anchor + """
                    if (tracePixel >= 0)
                        diffuseTrace[traceIndex].direction = uint4(as_type<uint3>(_60529), _60590 + 1u);""")
    anchor = "                    float2 _61259 = _2597.get_committed_triangle_barycentric_coord();"
    source = replace(source, anchor, anchor + """
                    if (tracePixel >= 0) {
                        diffuseTrace[traceIndex].primary = uint4(_61225, _61226, as_type<uint>(_61222),
                            sceneInstances._m0[_61225].materialSlice);
                        diffuseTrace[traceIndex].coordinatesAndVisibility.xy = as_type<uint2>(_61259);
                    }""")
    for word, variable, query, indent in [("z", "_62064", "_2596", 24), ("w", "_62417", "_2595", 20)]:
        space = " " * indent
        anchor = f"{space}uint {variable} = uint({query}.get_committed_intersection_type());"
        source = replace(source, anchor, anchor + f"\n{space}if (tracePixel >= 0) diffuseTrace[traceIndex].coordinatesAndVisibility.{word} = {variable} + 1u;")
    anchor = "                _60470 = _60469 + _63045;"
    return replace(source, anchor, """                if (tracePixel >= 0)
                    diffuseTrace[traceIndex].radianceAndQueries = uint4(as_type<uint3>(_63045), _60465 - _60464);
""" + anchor)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    raw = args.source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != SOURCE_SHA:
        raise ValueError("Unverified PSRay.metal")
    trace = HERE.parent / "stage-repeat/evidence/m6-frames.jsonl"
    rows = [json.loads(line) for line in trace.read_text().splitlines()]
    pixels = sorted({tuple(e["position"]) for row in rows if row["frame"] == FRAME
                     for stage in row.get("delta", ()) if stage["stage"] == "ray.diffuse"
                     for e in stage["examples"]})
    if len(pixels) != 11 or not all(0 <= x < WIDTH and 0 <= y < HEIGHT for x, y in pixels):
        raise ValueError("Expected the eleven previously identified diffuse receivers")
    args.output.mkdir()
    shader = args.output / "diffuse-trace.metal"
    air = args.output / "diffuse-trace.air"
    binary = args.output / "diffuse-trace.metallib"
    shader.write_text(build_shader(raw.decode(), pixels))
    subprocess.run(["xcrun", "metal", "-std=metal3.0", "-c", shader, "-o", air], check=True)
    subprocess.run(["xcrun", "metallib", air, "-o", binary], check=True)
    info = {"frame": FRAME, "width": WIDTH, "height": HEIGHT, "pixels": pixels, "originalMSL": SOURCE_SHA,
            "traceMSL": hashlib.sha256(shader.read_bytes()).hexdigest(),
            "traceMetallib": hashlib.sha256(binary.read_bytes()).hexdigest()}
    (args.output / "recipe.json").write_text(json.dumps(info, indent=2) + "\n")


if __name__ == "__main__":
    main()
