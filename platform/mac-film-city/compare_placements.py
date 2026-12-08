#!/usr/bin/env python3
"""Compare ordered placement dumps from the shared Windows and Mac generator."""
import csv
import gzip
import math
import sys

if len(sys.argv) != 3:
    raise SystemExit("Usage: compare_placements.py <mac.csv> <windows.csv>")
def open_text(path):
    return gzip.open(path, "rt", newline="") if path.endswith(".gz") else open(path, newline="")

with open_text(sys.argv[1]) as stream:
    mac = list(csv.reader(stream))
with open_text(sys.argv[2]) as stream:
    windows = list(csv.reader(stream))
if len(mac) != len(windows) or not mac:
    raise SystemExit(f"Placement count differs: Mac {len(mac)}, Windows {len(windows)}")
maximum = 0.0
for row, (a, b) in enumerate(zip(mac, windows)):
    if len(a) != 24 or len(b) != 24 or a[:6] != b[:6] or a[-2:] != b[-2:]:
        raise SystemExit(f"Placement identity or chunk differs at row {row}")
    for column in range(6, 22):
        x, y = float(a[column]), float(b[column])
        if not math.isfinite(x) or not math.isfinite(y):
            raise SystemExit(f"Nonfinite placement at row {row}, column {column}")
        maximum = max(maximum, abs(x - y))
if maximum > 0.0001:
    raise SystemExit(f"Placement float delta {maximum:.9g} exceeds 0.0001")
print(f"{len(mac)} ordered placements matched; maximum absolute float delta {maximum:.9g}")
