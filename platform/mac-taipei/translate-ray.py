import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys


def run(args):
    subprocess.run(args, check=True)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


staging = Path(sys.argv[1])
verification = json.loads((staging / "provenance.json").read_text())
source = Path("assets/shaders")
for name, digest in verification["inputs"].items():
    assert sha256(source / name) == digest, f"Source drift: {name}"
objects = []
report = {}
stages = [
    ("PSRay", "PSMain", "m2-mesh-ps"),
    ("PSRayCutout", "PSMain", "m2-mesh-cutout-ps"),
    ("PSRaySky", "PSSky", "m2-sky-ps"),
]
for stage, original_entry, raster_stage in stages:
    src = staging / f"{stage}.spv"
    reflection = staging / f"{stage}.json"
    metal = staging / f"{stage}.metal"
    air = staging / f"{stage}.air"
    assert sha256(src) == verification["outputs"][src.name]
    run(["spirv-cross", src, "--reflect", "--output", reflection])
    run(["spirv-cross", src, "--msl", "--msl-version", "30000",
         "--rename-entry-point", original_entry, stage, "frag", "--output", metal])
    generated = metal.read_text()
    helper = "\nintersection_params spvMakeIntersectionParams(uint flags)\n"
    assert generated.count(helper) == 1, f"Unexpected ray helper definition in {stage}"
    # Each SPIRV-Cross translation unit emits this helper with external linkage.
    generated = generated.replace(helper, "\nstatic inline" + helper.replace("\n", " ", 1))
    metal.write_text(generated)
    source_lines = generated.splitlines()
    signature = next(line for line in source_lines
                     if re.search(rf"\bfragment\s+\w+\s+{stage}\(", line) and "[[buffer(" in line)
    indices = {name: [kind, int(index)] for name, kind, index in
               re.findall(r"(\w+) \[\[(buffer|texture|sampler)\((\d+)\)\]\]", signature)}
    assert len(indices) == len({(kind, index) for kind, index in indices.values()}), stage
    assert indices.get("scene", [None])[0] == "buffer", f"{stage} lost the acceleration structure"
    ref = json.loads(reflection.read_text())
    raster = json.loads((Path("docs/shader-reflection") / f"{raster_stage}.json").read_text())
    expected = {b["name"]: b for b in raster.get("ubos", []) if b["name"] in {"type.Scene", "type.Draw"}}
    compared = []
    for block in ref.get("ubos", []):
        if block["name"] not in expected:
            continue
        base = expected[block["name"]]
        ref_type = ref["types"][block["type"]]
        base_type = raster["types"][base["type"]]
        assert block["block_size"] == base["block_size"], (stage, block["name"], "size")
        assert ref_type["members"] == base_type["members"], (stage, block["name"], "members")
        compared.append({"name": block["name"], "hlsl_bytes": block["block_size"]})
    assert any(block["name"] == "type.Scene" for block in compared), stage
    run(["xcrun", "metal", "-std=metal3.0", "-mmacosx-version-min=26.0", "-c", metal, "-o", air])
    objects.append(air)
    report[stage] = {
        "raster_counterpart": raster_stage,
        "same_source_constant_layout": compared,
        "metal_indices_for_render_adapter": indices,
        "metal_sha256": sha256(metal),
    }
out = staging / "boo-ray-materials.metallib"
run(["xcrun", "metallib", *objects, "-o", out])
(staging / "conversion.json").write_text(json.dumps({
    "source": verification["revision"],
    "shader_tree": verification["shader_tree"],
    "metallib": out.name,
    "metallib_sha256": sha256(out),
    "stages": report,
}, indent=2) + "\n")
print(staging / "conversion.json")
