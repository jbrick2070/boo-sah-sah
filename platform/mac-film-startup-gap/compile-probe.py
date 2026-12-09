#!/usr/bin/env python3
"""Measure fresh glass pipeline compilation without changing the shared cache."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import secrets
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
VERIFIED_SOURCE = "daec8795ddd9ad861d03f897a9305347ec6ca26572a723c43d9deb9b5c17e1eb"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(raster, output):
    shader = raster / "PSGlass.metal"
    if digest(shader) != VERIFIED_SOURCE:
        raise ValueError("Expected the verified raster translation of PSGlass")
    library = raster / "raster.metallib"
    source = shader.read_text()
    samples = []
    with tempfile.TemporaryDirectory(prefix="boo-glass-compile-") as directory:
        work = Path(directory)
        probe = work / "probe"
        subprocess.run(
            ["xcrun", "clang++", "-std=c++20", "-O2", "-fobjc-arc", HERE / "compile-probe.mm",
             "-framework", "Foundation", "-framework", "Metal", "-o", probe], check=True,
        )
        for first in ("async", "sync", "async", "sync"):
            name = "PSGlassProbe" + secrets.token_hex(8)
            renamed, count = re.subn(r"\bPSGlass\(", name + "(", source)
            if count != 1:
                raise ValueError("Expected a single PSGlass entry point")
            metal = work / (name + ".metal")
            air = work / (name + ".air")
            variant = work / (name + ".metallib")
            metal.write_text(renamed)
            subprocess.run(["xcrun", "metal", "-std=metal3.0", "-c", metal, "-o", air], check=True)
            subprocess.run(["xcrun", "metallib", air, "-o", variant], check=True)
            other = "sync" if first == "async" else "async"
            for phase, mode in (("new_symbol", first), ("same_symbol", first), ("other_api", other)):
                result = subprocess.check_output([probe, library, variant, name, mode], text=True)
                times = {key: float(value) for key, value in
                         re.findall(r"([a-z]+_ms)=([0-9.]+)", result)}
                expected = {"sync_ms"} if mode == "sync" else {"request_ms", "callback_ms"}
                if times.keys() != expected:
                    raise ValueError(f"Unexpected {mode} timing output: {result.strip()}")
                samples.append({"symbol": name, "library_sha256": digest(variant),
                                "phase": phase, "mode": mode, **times})
    with output.open("x") as stream:
        json.dump({"vertex_library_sha256": digest(library), "glass_source_sha256": digest(shader),
                   "probe_source_sha256": digest(HERE / "compile-probe.mm"),
                   "samples": samples}, stream, indent=2)
        stream.write("\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raster", type=Path, help="verified raster build containing PSGlass.metal")
    parser.add_argument("output", type=Path, help="new JSON report path")
    args = parser.parse_args()
    run(args.raster.resolve(), args.output)
