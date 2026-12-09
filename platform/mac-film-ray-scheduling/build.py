#!/usr/bin/env python3
"""Build a private render-and-compute comparison of the authored four diffuse paths."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("path_loop", HERE.parent / "mac-film-ray-profile/path-loop.py")
path_loop = importlib.util.module_from_spec(spec)
spec.loader.exec_module(path_loop)

RECORDS = """struct ReplayReceiver {
    float4 origin;
    float4 normal;
    uint4 path;
};
struct ReplayValue {
    packed_float4 totals;
    uint queries;
};
"""
BUFFER_ARGUMENTS = """constant type_Scene& Scene [[buffer(0)]],
    device type_StructuredBuffer_InstanceData& sceneInstances [[buffer(2)]],
    device type_StructuredBuffer_uint& meshFirstIndices [[buffer(3)]],
    device type_StructuredBuffer_Vertex& vertices [[buffer(4)]],
    device type_StructuredBuffer_uint& indices [[buffer(5)]],
    raytracing::acceleration_structure<raytracing::instancing> scene [[buffer(6)]],
    texture2d<float> tensorField [[texture(0)]],
    texture2d_array<float> gAlbedoAlphaTex [[texture(1)]],
    texture2d_array<float> gOrmtTex [[texture(3)]],
    texture2d_array<float> gEnvHdrTex [[texture(4)]],
    sampler linearClamp [[sampler(0)]],
    sampler anisoWrap [[sampler(1)]],
    sampler equirectSampler [[sampler(2)]],
    device const ReplayReceiver *receivers [[buffer(10)]],
    device atomic_uint *claims [[buffer(11)]],
    device ReplayValue *results [[buffer(12)]],
    uint id [[thread_position_in_grid]]"""
EVALUATE = """evaluateDiffusePath(Scene, sceneInstances, meshFirstIndices,
            vertices, indices, tensorField, gAlbedoAlphaTex, gOrmtTex, gEnvHdrTex,
            linearClamp, anisoWrap, equirectSampler, scene, bool(receiver.path.y & 1u),
            receiver.normal.xyz, bool(receiver.path.y & 2u), bool(receiver.path.y & 4u), receiver.path.z,
            bool(receiver.path.y & 8u), receiver.path.x, QUERY_START, SAMPLE, receiver.origin.xyz)"""


def shader(source, reuse):
    source = path_loop.outline(source)
    inject = path_loop.replace_once
    source = inject(source, "struct PathSample {", RECORDS + "\nstruct PathSample {")
    original = "bool gl_FrontFacing [[front_facing]])"
    source = inject(source, original, original[:-1] + """,
    device ReplayReceiver* receivers [[buffer(10)]],
    device atomic_uint* claims [[buffer(11)]],
    device ReplayValue* reference [[buffer(12)]])""")
    loop = "            for (uint _60471 = 0u; _60471 < _60462;"
    if reuse:
        source = inject(source, "struct ReplayReceiver {",
                        "constant bool collectReceivers [[function_constant(0)]];\nstruct ReplayReceiver {")
        source = inject(source, "device ReplayValue* reference [[buffer(12)]])",
                        "device ReplayValue* reference [[buffer(12)]], device atomic_uint* replayCounts [[buffer(13)]])")
        source = inject(source, "        if (_10216 > 0.0)\n",
                        "        if (collectReceivers && _10216 <= 0.0) return {};\n        if (_10216 > 0.0)\n")
        source = inject(source, "\n    if (_10216 > 0.0)\n",
                        "\n    if (collectReceivers) return {};\n    if (_10216 > 0.0)\n")
        source = inject(source, loop, """            bool reused = false;
            if (_60462 == 4u && _60445 < Scene.width && _60448 < Scene.height) {
                const uint flags = uint(_2642) | (uint(_2770) << 1u) | (uint(_3422) << 2u) | (uint(_7320) << 3u);
                const ReplayReceiver current = {
                    float4(in.in_var_TEXCOORD0 + (_2753 * 0.00999999977648258209228515625), 0.0),
                    float4(_2753, 0.0), uint4(_60459, flags, _7319, 0u)
                };
                if (collectReceivers) {
                    if (atomic_fetch_add_explicit(&claims[_60452], 1u, memory_order_relaxed) == 0u)
                        receivers[_60452] = current;
                } else {
                    if (atomic_load_explicit(&claims[_60452], memory_order_relaxed) == 1u) {
                        const ReplayReceiver captured = receivers[_60452];
                        reused = all(as_type<uint4>(captured.origin) == as_type<uint4>(current.origin)) &&
                                 all(as_type<uint4>(captured.normal) == as_type<uint4>(current.normal)) &&
                                 all(captured.path == current.path);
                        if (reused) {
                            const ReplayValue value = reference[_60452];
                            _60469 = float4(value.totals).xyz;
                            _60467 = value.totals.w;
                            _60464 = _56393 + value.queries;
                        }
                    }
                    atomic_fetch_add_explicit(&replayCounts[_60452], reused ? 0x10000u : 1u, memory_order_relaxed);
                }
            }
            if (collectReceivers) return {};
            if (!reused)
""" + loop)
    else:
        source = inject(source, loop, """            const uint receiverIndex = _60452;
                const bool record = _60462 == 4u && _60445 < Scene.width && _60448 < Scene.height &&
                    atomic_fetch_add_explicit(&claims[receiverIndex], 1u, memory_order_relaxed) == 0u;
                if (record) {
                    uint flags = uint(_2642) | (uint(_2770) << 1u) | (uint(_3422) << 2u) | (uint(_7320) << 3u);
                    receivers[receiverIndex] = {float4(in.in_var_TEXCOORD0 + (_2753 * 0.00999999977648258209228515625), 0.0),
                                                float4(_2753, 0.0), uint4(_60459, flags, _7319, 0u)};
                }
    """ + loop)
        source = inject(source, "            bool _63052;", """            if (record) {
                    reference[receiverIndex] = {packed_float4(_60469.x, _60469.y, _60469.z, _60467), _60464 - _56393};
                }
                bool _63052;""")
    replay = (HERE / "Replay.metal.inc").read_text()
    for token, code in {
        "@ARGUMENTS@": BUFFER_ARGUMENTS,
        "@EVALUATE_SERIAL@": EVALUATE.replace("QUERY_START", "queries").replace("SAMPLE", "sampleIndex"),
        "@EVALUATE_PARALLEL@": EVALUATE.replace("QUERY_START", "0u").replace("SAMPLE", "id % 4u"),
    }.items():
        replay = inject(replay, token, code) if token != "@ARGUMENTS@" else replay.replace(token, code)
    if reuse:
        replay = inject(replay, "!atomic_load_explicit(&claims[id], memory_order_relaxed)) return;\n    const auto receiver",
                        "atomic_load_explicit(&claims[id], memory_order_relaxed) != 1u) return;\n    const auto receiver")
    return source + "\n" + replay


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reuse", action="store_true")
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    raw = args.source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != path_loop.SOURCE_SHA256:
        raise ValueError("Expected the verified ray shader translation")
    args.output.mkdir()
    msl = args.output / "capture.metal"
    air = args.output / "capture.air"
    lib = args.output / "capture.metallib"
    msl.write_text(shader(raw.decode(), args.reuse))
    subprocess.run(["xcrun", "metal", "-std=metal3.0", "-c", msl, "-o", air], check=True)
    subprocess.run(["xcrun", "metallib", air, "-o", lib], check=True)
    hashes = {"originalMSL": path_loop.SOURCE_SHA256, "captureMSL": hashlib.sha256(msl.read_bytes()).hexdigest(),
              "captureMetallib": hashlib.sha256(lib.read_bytes()).hexdigest()}
    (args.output / "recipe.json").write_text(json.dumps(hashes, indent=2) + "\n")


if __name__ == "__main__":
    main()
