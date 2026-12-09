#!/usr/bin/env python3
"""Validate and compare the native Metal and DXR hit records."""
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys

VARIANTS = (
    "capturedOrder",
    "reversedOrder",
    "firstAlone",
    "secondAlone",
    "raisedSecond",
    "raisedSecondReversed",
)
HIT = struct.Struct("<4I")
CAPTURE = Path(__file__).resolve().parent.parent / "diffuse-probe/evidence/m6.json"


def read_hits(path, cases):
    data = path.read_bytes()
    if len(data) != len(cases) * len(VARIANTS) * HIT.size:
        raise ValueError(f"Unexpected hit record count in {path}")
    records = iter(HIT.iter_unpack(data))
    runs = []
    for case in cases:
        first, second = (int(key.split(":")[0]) for key in case["primary"])
        expected = ((first, second), (first, second), (first,), (second,),
                    (first, second), (first, second))
        materials = dict(zip((first, second), case["materials"]))
        hits = {}
        for variant, eligible in zip(VARIANTS, expected):
            hit_kind, instance, distance_bits, primitive = next(records)
            distance = struct.unpack("<f", struct.pack("<I", distance_bits))[0]
            if hit_kind != 1 or instance not in eligible or primitive != 0 or not 0.008 <= distance <= 3200:
                raise ValueError(f"Invalid {path.name} hit for {case['pixel']} at {variant}")
            hits[variant] = {
                "instance": instance,
                "material": materials[instance],
                "distanceBits": distance_bits,
                "distance": distance,
            }
        runs.append(hits)
    return runs


def main(packet, report):
    capture = CAPTURE.read_bytes()
    source = json.loads(capture)
    cases = source["observedTies"]
    result = {
        "captureSHA256": sha256(capture).hexdigest(),
        "packetSHA256": sha256(packet.read_bytes()).hexdigest(),
        "metalDevice": (report / "metal.log").read_text().splitlines()[-1],
        "dxrDevice": (report / "dxr.log").read_text().splitlines()[-1],
        "cases": [],
    }
    metal = read_hits(report / "metal.bin", cases)
    dxr = read_hits(report / "dxr.bin", cases)
    for case, m, d in zip(cases, metal, dxr):
        adjusted = [hits[variant]["instance"] for hits in (m, d) for variant in VARIANTS[-2:]]
        result["cases"].append({
            "pixel": case["pixel"],
            "pathIndex": case["pathIndex"],
            "capturePrimitives": case["primary"],
            "materials": case["materials"],
            "capturedDistanceBits": case["exactDistanceBits"],
            "sameWinnerAcrossAPIsAndOrders": len({
                hits[variant]["instance"] for hits in (m, d) for variant in VARIANTS[:2]
            }) == 1,
            "raisedSecondSameWinnerAcrossAPIsAndOrders": len(set(adjusted)) == 1,
            "metal": m,
            "dxr": d,
        })
    (report / "comparison.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
