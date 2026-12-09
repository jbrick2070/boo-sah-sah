#!/usr/bin/env python3
"""Build a private source profile with two atlas descriptor policies."""
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
work = Path(sys.argv[1]).resolve()
subprocess.run([sys.executable, str(HERE.parent / "prepare.py"), work], cwd=ROOT, check=True)
checkout = work / "checkout"
# Keep every translation unit and dependent header on the same Snapshot definition.
for component in ["mac-film-ray-coordinator", "mac-film-ray-vehicles", "mac-film-ray-parcel"]:
    private = checkout / "platform" / component
    original = private.resolve()
    if private.is_symlink():
        private.unlink()
        private.mkdir()
        for child in original.iterdir():
            (private / child.name).symlink_to(child, target_is_directory=child.is_dir())


def edit(relative, *changes):
    path = checkout / relative
    if not path.parent.resolve().is_relative_to(checkout):
        raise ValueError(f"Expected a private parent for {relative}")
    source = path.read_text()
    for before, after in changes:
        if source.count(before) != 1:
            raise ValueError(f"Missing unique anchor in {relative}: {before!r}")
        source = source.replace(before, after)
    if path.is_symlink():
        path.unlink()
    path.write_text(source)


# The worker inherits the policy chosen when its coordinator was constructed.
edit("platform/mac-film-ray-coordinator/Coordinator.mm",
     ("namespace macfilm::rays {", """#include <cstdlib>
namespace macfilm::rays {
extern thread_local bool booProfilePreferIntersection;"""),
     ("    std::unique_ptr<Atlas> atlas; // worker only",
      "    std::unique_ptr<Atlas> atlas; // worker only\n    bool preferIntersection = false;"),
     ("""            if (!s->atlas)
                s->atlas = Atlas::create(s->device, s->catalog, s->generated, error);""", """            if (!s->atlas) {
                booProfilePreferIntersection = s->preferIntersection;
                s->atlas = Atlas::create(s->device, s->catalog, s->generated, error);
                booProfilePreferIntersection = false;
            }"""),
     ("    p->s->device = device;", """    p->s->device = device;
    const char *policy = getenv("BOO_PROFILE_AS_POLICY");
    p->s->preferIntersection = policy && policy[0] == '1';"""))

# Preserve the mirror isolation when an untouched directory is still a symlink.
atlas_dir = checkout / "platform/mac-film-ray-atlas"
assert not atlas_dir.is_symlink()
edit("platform/mac-film-ray-atlas/RayAtlas.hpp",
     ("    uint32_t newlyBuilt", "    bool prefersIntersection = false;\n    uint32_t newlyBuilt"))
edit("platform/mac-film-ray-atlas/RayAtlas.mm",
     ("namespace macfilm::rays {", """namespace macfilm::rays {
thread_local bool booProfilePreferIntersection = false;"""),
     ("    bool readOnly=false;", "    bool readOnly=false, preferIntersection=false;"),
     ("        p->provider = std::move(provider);", """        p->preferIntersection = booProfilePreferIntersection;
        p->provider = std::move(provider);"""),
     ("                    auto desc = [MTLPrimitiveAccelerationStructureDescriptor descriptor];",
      """                    auto desc = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
                    if (preferIntersection) {
                        if (@available(macOS 26.0, *)) desc.usage = MTLAccelerationStructureUsagePreferFastIntersection;
                        else require(false, "PreferFastIntersection requires macOS 26");
                    }"""),
     ("        result->scene = as;", """        result->prefersIntersection = preferIntersection;
        result->scene = as;"""))

edit("platform/mac-film-ray-overlay/RayOverlay.mm",
     ("#include <bit>", "#include <bit>\n#include <cstdlib>"),
     ("        return {true, s.authoredOpaque.size()", """        if (const char *path = getenv("BOO_PROFILE_AS_RECEIPT")) {
            NSDictionary *receipt = @{@"preferIntersection": @(s.prefersIntersection),
                @"instances": @(s.origins.size()), @"opaqueDraws": @(s.authoredOpaque.size()),
                @"blasBytes": @(s.blasBytes), @"cachedBlasBytes": @(s.cachedBlasBytes),
                @"tlasBytes": @(s.tlasBytes), @"currentBuildBytes": @(s.currentBuildBytes)};
            NSData *data = [NSJSONSerialization dataWithJSONObject:receipt options:0 error:nil];
            ok([data writeToFile:@(path) atomically:YES], "Failed to report AS policy");
        }
        return {true, s.authoredOpaque.size()"""))

entry = checkout / "platform/mac-film-quality-sweep/main.swift"
source = entry.read_text()
entry.write_text(source[:source.index("func run(_ w:Int")] + (HERE / "main.swift.inc").read_text())
