#!/usr/bin/env python3
"""Compile two isolated variants of the original diffuse path loop."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import textwrap

SOURCE_SHA256 = "69d3a632445c4074ec54f454fb13393a1b0ce97b19695323ebec37b2af285c57"
FRAGMENT = "[[ early_fragment_tests ]] fragment PSMain_out PSMain("


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Unexpected translated shader anchor {old!r}")
    return source.replace(old, new, 1)


def unroll(source):
    # The comparison graph selects this only for its known High recipe.
    source = replace_once(source, "uint _60462 = 1u << ((_10173 - 1u) & 31u);",
                          "const uint _60462 = 4u;")
    loop = "            for (uint _60471 = 0u; _60471 < _60462;"
    return replace_once(source, loop, "            #pragma unroll 4\n" + loop)


def outline(source):
    # These are the inputs that originate outside one translated path sample.
    # Global sky lookup tables and the original ray functions stay in place.
    parameters = [
        ("constant type_Scene&", "Scene"),
        ("device type_StructuredBuffer_InstanceData&", "sceneInstances"),
        ("device type_StructuredBuffer_uint&", "meshFirstIndices"),
        ("device type_StructuredBuffer_Vertex&", "vertices"),
        ("device type_StructuredBuffer_uint&", "indices"),
        ("texture2d<float>", "tensorField"),
        ("texture2d_array<float>", "gAlbedoAlphaTex"),
        ("texture2d_array<float>", "gOrmtTex"),
        ("texture2d_array<float>", "gEnvHdrTex"),
        ("sampler", "linearClamp"),
        ("sampler", "anisoWrap"),
        ("sampler", "equirectSampler"),
        ("raytracing::acceleration_structure<raytracing::instancing>", "scene"),
        ("bool", "_2642"),
        ("float3", "_2753"),
        ("bool", "_2770"),
        ("bool", "_3422"),
        ("uint", "_7319"),
        ("bool", "_7320"),
        ("uint", "_60459"),
        ("uint", "_60464"),
        ("uint", "_60471"),
        ("float3", "_60477"),
    ]
    start = "                float _63044;\n"
    end = "                _60470 = _60469 + _63045;"
    body = source[source.index(start):source.index(end)]
    if not body or source.count(start) != 1 or source.count(end) != 1:
        raise ValueError("Could not locate the translated diffuse path sample")
    declarations = ",\n    ".join(f"{type_name} {name}" for type_name, name in parameters)
    arguments = ", ".join(name for _, name in parameters)
    helper = f"""struct PathSample {{
    float distance;
    float3 radiance;
    uint queries;
}};
__attribute__((noinline)) PathSample evaluateDiffusePath(
    {declarations})
{{
    uint _60465;
{textwrap.indent(textwrap.dedent(body).rstrip(), '    ')}
    return {{_63044, _63045, _60465}};
}}

"""
    invocation = f"""                PathSample sample = evaluateDiffusePath({arguments});
                float _63044 = sample.distance;
                float3 _63045 = sample.radiance;
                _60465 = sample.queries;
"""
    return replace_once(replace_once(source, body, invocation), FRAGMENT, helper + FRAGMENT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="verified PSRay.metal")
    parser.add_argument("output", type=Path, help="new private output directory")
    parser.add_argument("variant", choices=("unroll", "outline"))
    args = parser.parse_args()

    raw = args.source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != SOURCE_SHA256:
        raise ValueError("Unverified ray shader translation")
    transform = unroll if args.variant == "unroll" else outline
    msl = transform(raw.decode())
    args.output.mkdir()
    shader = args.output / "variant.metal"
    air = args.output / "variant.air"
    library = args.output / "variant.metallib"
    shader.write_text(msl)
    subprocess.run(["xcrun", "metal", "-std=metal3.0", "-c", shader, "-o", air], check=True)
    subprocess.run(["xcrun", "metallib", air, "-o", library], check=True)
    recipe = {"variant": args.variant, "originalMSL": SOURCE_SHA256,
              "variantMSL": hashlib.sha256(shader.read_bytes()).hexdigest(),
              "variantSHA256": hashlib.sha256(library.read_bytes()).hexdigest()}
    (args.output / "recipe.json").write_text(json.dumps(recipe, indent=2) + "\n")


if __name__ == "__main__":
    main()
