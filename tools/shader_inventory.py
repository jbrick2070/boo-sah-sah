#!/usr/bin/env python3
"""Lists the compiled shaders the player loads, read from its own source.

The package checks used to keep lists by hand, which missed shaders added later. A shader counts as
loaded when its file name appears in src/ or include/. The names release 2.6.0 checked by hand stay required
whatever that search finds.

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
# The shaders the package checks of release 2.6.0 named by hand. They stay required even if the search below
# stops finding them, so a change in how the source spells a name cannot drop a shader from the checks.
# Take a name out only when the shader itself is retired.
PINNED = {
    "dlss_resolve", "froxel_fog_composite_cs", "froxel_fog_filter_cs", "froxel_fog_inject_cs",
    "froxel_fog_integrate_cs", "m0_test_vs", "m1_bloom_down", "m1_bloom_up", "m1_composite", "m1_composite_vs",
    "m1_dxr_scene", "m1_hud_cache", "m1_hud_cache_clean", "m1_nv12_pack_cs", "m1_particles_ps",
    "m1_particles_sub_cs", "m1_particles_vs", "m1_present_cached", "m1_present_cached_frame_generation",
    "m1_present_clean", "m1_present_clean_frame_generation", "m1_present_frame_generation", "m1_present_hud",
    "m1_raster_scene", "m1_tensor_sub_cs", "m2_accum_blend_ps", "m2_accum_resolve_ps", "m2_accum_vs",
    "m2_denoise_resolve_ps", "m2_depth_cutout_ps", "m2_facade_ps", "m2_mesh_cutout_ps", "m2_mesh_glass_ps",
    "m2_mesh_ps", "m2_mesh_rt_cutout_ps", "m2_mesh_rt_ps", "m2_mesh_vs", "m2_motion_cutout_ps", "m2_motion_ps",
    "m2_motion_vs", "m2_nrd_pack_cs", "m2_nrd_unpack_ps", "m2_sky_motion_ps", "m2_sky_ps", "m2_sky_rt_ps",
    "m2_sky_vs", "motion_blur_cs",
}
NAME = re.compile(r'"(?:assets/shaders/)?([A-Za-z0-9_]+)\.cso"')


def loaded(root=ROOT):
    names = set()
    for folder in ("src", "include"):
        for path in sorted((Path(root) / folder).rglob("*")):
            if path.suffix in (".cpp", ".hpp", ".h") and path.is_file():
                names.update(NAME.findall(path.read_text(encoding="utf-8", errors="replace")))
    return names


def not_found(names):
    """Pinned shaders the search no longer finds: the search is broken, or a retired shader is still pinned."""
    return sorted((PINNED | LINALG) - set(names))


def inventory(root=ROOT, names=None):
    names = loaded(root) if names is None else set(names)
    def files(chosen):
        return [f"assets/shaders/{name}.cso" for name in sorted(chosen)]
    return {"required": files((names | PINNED) - LINALG - TEST_RIG), "linalg": files(LINALG), "test_rig": files(names & TEST_RIG)}


def check(folder, lists):
    """Problems with the .cso files in a folder: missing, empty, or loaded by nothing."""
    found = {f"assets/shaders/{path.name}": path.stat().st_size if path.is_file() else 0 for path in Path(folder).glob("*.cso")}
    problems = [f"Missing or empty shader: {name}" for name in lists["required"] if found.get(name, 0) <= 0]
    known = {name for group in lists.values() for name in group}
    # A shader that may be left out (SM 6.10, test rig) may still not be empty when it is there.
    problems += [f"Empty shader: {name}" for name in sorted((set(found) & known) - set(lists["required"])) if found[name] <= 0]
    problems += [f"Shader nothing loads: {name}" for name in sorted(set(found) - known)]
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", metavar="DIR", help="folder holding the .cso files")
    args = parser.parse_args()
    names = loaded()
    lost = not_found(names)
    if lost:
        # Fail before any list is printed, so a package check cannot go on with a search that lost a name.
        print("The search of src/ and include/ no longer finds: " + ", ".join(lost), file=sys.stderr)
        return 1
    lists = inventory(names=names)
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
