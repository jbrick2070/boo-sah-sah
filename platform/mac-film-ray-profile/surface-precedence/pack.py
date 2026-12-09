#!/usr/bin/env python3
"""Pack the six documented diffuse ties as isolated world-space triangle pairs."""
from pathlib import Path
import json
import struct
import sys

here = Path(__file__).resolve().parent
source = json.loads((here.parent / "diffuse-probe/evidence/m6.json").read_text())
geometry = source["triangleGeometry"]
output = Path(sys.argv[1])
packet = bytearray()
for row in source["observedTies"]:
    first, second = row["primary"]
    ids = [int(x.split(":")[0]) for x in (first, second)]
    vertices = [p for key in (first, second) for vertex in geometry[key]["triangleWorld"] for p in vertex]
    assert len(vertices) == 18 and first != second
    ray = row["receiverOrigin"] + [0.008] + row["rayDirection"] + [3200.0]
    packet += struct.pack("<26f2I", *vertices, *ray, *ids)
assert len(packet) == 6 * 112
output.write_bytes(packet)
