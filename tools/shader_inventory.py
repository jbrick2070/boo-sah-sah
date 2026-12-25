#!/usr/bin/env python3
"""Lists the compiled shaders the player loads, read from its own source.

The package checks used to keep lists by hand, which missed shaders added later. A shader counts as
loaded when its file name appears in src/ or include/.

  python tools/shader_inventory.py                 print the lists as JSON
  python tools/shader_inventory.py --check <dir>   compare with the .cso files in a build or stage folder
"""
import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Built only with the retail SM 6.10 compiler, and only expected in Store packages.
LINALG = {"neural_ntc_decode_tc_cs", "neural_nrc_infer_tc_cs", "neural_composite_tc_cs"}
# PhysX test rig; never in a release.
TEST_RIG = {"flow_smoke_cs"}
NAME = re.compile(r'"(?:assets/shaders/)?([A-Za-z0-9_]+)\.cso"')


def loaded(root=ROOT):
    names = set()
    for folder in ("src", "include"):
        for path in sorted((root / folder).rglob("*")):
            if path.suffix in (".cpp", ".hpp", ".h"):
                names.update(NAME.findall(path.read_text(encoding="utf-8", errors="replace")))
    return names


def inventory(root=ROOT):
    names = loaded(root)
    def files(chosen):
        return [f"assets/shaders/{name}.cso" for name in sorted(chosen)]
    return {"required": files(names - LINALG - TEST_RIG), "linalg": files(names & LINALG), "test_rig": files(names & TEST_RIG)}


def check(folder, lists):
    """Problems with the .cso files in a folder: missing, empty, or loaded by nothing."""
    found = {f"assets/shaders/{path.name}": path.stat().st_size for path in Path(folder).glob("*.cso")}
    problems = [f"Missing or empty shader: {name}" for name in lists["required"] if found.get(name, 0) <= 0]
    known = {name for group in lists.values() for name in group}
    problems += [f"Shader nothing loads: {name}" for name in sorted(set(found) - known)]
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", metavar="DIR", help="folder holding the .cso files")
    args = parser.parse_args()
    lists = inventory()
    if args.check is None:
        print(json.dumps(lists, indent=1))
        return 0
    problems = check(args.check, lists)
    for problem in problems:
        print(problem, file=sys.stderr)
    if not problems:
        print(f"All {len(lists['required'])} shaders the player loads are in {args.check}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
