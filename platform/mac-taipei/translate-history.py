"""Validate the transferred authored history stages and assemble their Metal library."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

source = Path(sys.argv[1])
native = source / "metal"
native.mkdir(exist_ok=True)
provenance = json.loads((source / "provenance.json").read_text())

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

for name, expected in provenance["inputs"].items():
    if digest(Path("assets/shaders") / name) != expected:
        raise ValueError(f"Current shader source does not match the Windows input: {name}")

expected_slots = {
    "VSAccum": {},
    "PSAccumBlend": {"accumSrc": ["texture", 0]},
    "PSAccumResolve": {"accumSrc": ["texture", 0]},
    "PSDeterministicResolve": {
        "DenoiseResolveCB": ["buffer", 0],
        "gResNormRough": ["texture", 0],
        "gResDiffRadHit": ["texture", 1],
        "gResSpecRadHit": ["texture", 2],
        "gResModViewZ": ["texture", 3],
    },
}
entries = ("ubos", "ssbos", "separate_images", "separate_samplers", "images", "textures")
slots = {}
objects = []
for name, expected in expected_slots.items():
    spv = source / f"{name}.spv"
    msl = native / f"{name}.metal"
    obj = native / f"{name}.air"
    if digest(spv) != provenance["outputs"][spv.name]:
        raise ValueError(f"SPIR-V artifact hash drift: {name}")
    reflection = json.loads(subprocess.check_output(["spirv-cross", spv, "--reflect"]))
    (native / f"{name}.reflect.json").write_text(json.dumps(reflection, indent=2) + "\n")
    if name == "PSDeterministicResolve":
        block, = reflection["ubos"]
        members = reflection["types"][block["type"]]["members"]
        if block["block_size"] != 16 or {m["name"]: m["offset"] for m in members} != {
            "gResTexSize": 0, "gResSpatialScale": 8, "gResFlags": 12
        }:
            raise ValueError("Spatial resolve constants have an unexpected ABI")
    bindings = [r for group in entries for r in reflection.get(group, [])]
    if len(bindings) != len({(r["set"], r["binding"]) for r in bindings}):
        raise ValueError(f"Ambiguous SPIR-V binding: {name}")
    subprocess.run(["spirv-cross", spv, "--msl", "--msl-version", "30000", "--output", msl], check=True)
    signature = next(line for line in msl.read_text().splitlines()
                     if re.search(rf"\b(vertex|fragment)\b.*\b{name}\(", line))
    found = {
        symbol: [kind, int(index)] for symbol, kind, index in
        re.findall(r"\b(\w+)\s*\[\[(buffer|texture|sampler)\((\d+)\)\]\]", signature)
    }
    if found != expected or found.keys() != {r["name"].removeprefix("type.") for r in bindings}:
        raise ValueError(f"History binding mismatch for {name}: {found}")
    slots[name] = found
    subprocess.run(["xcrun", "metal", "-std=metal3.0", "-mmacosx-version-min=26.0",
                    "-c", msl, "-o", obj], check=True)
    objects.append(obj)

library = native / "history.metallib"
bindings_path = native / "bindings.json"
subprocess.run(["xcrun", "metallib", *objects, "-o", library], check=True)
bindings_path.write_text(json.dumps(slots, indent=2, sort_keys=True) + "\n")
(native / "translation.json").write_text(json.dumps({
    "revision": provenance["revision"],
    "shader_tree": provenance["shader_tree"],
    "inputs": provenance["inputs"],
    "metallib": digest(library),
    "bindings": digest(bindings_path),
}, indent=2, sort_keys=True) + "\n")
print(f"Verified and compiled {', '.join(slots)} in {native}")
