#!/usr/bin/env python3
"""Add readbacks to a private copy of the full ray graph."""
from pathlib import Path
import subprocess
import sys

here = Path(__file__).resolve().parent
work = Path(sys.argv[1]).resolve()
root = here.parents[2]
subprocess.run([sys.executable, str(here.parent / "as-usage/prepare.py"), work], cwd=root, check=True)
checkout = work / "checkout"

pipeline = checkout / "platform/mac-film-integration/FilmPipeline.swift"
assert not pipeline.is_symlink() and pipeline.resolve().is_relative_to(checkout)
swift = pipeline.read_text()
edits = [
    ("""#if BOO_ORIGINAL_RAY_OVERLAY
            if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionSolidPackets""",
     """            try stageTrace?.copy(command, [
                ("opaque.depth", targets.depth), ("opaque.distance", targets.meshDistance), ("opaque.hdr", targets.hdr)
            ])
#if BOO_ORIGINAL_RAY_OVERLAY
            if let originalTensor { try stageTrace?.copy(command, [("ray.inputTensor", originalTensor)]) }
            if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionSolidPackets"""),
    ("""                            ray.encode(afterSourceOpaque:command,sample:UInt64(frame),timeline:sequence,live:&live,camera:&camera,
                                allowPartial:true,hdr:t.base,storedDepth:targets.depth,tensor:originalTensor,
                                splitGuides:[t.guides.normalRoughness,t.guides.diffuse,t.guides.specular,t.guides.modulationDepth])""",
     """                            let drew = ray.encode(afterSourceOpaque:command,sample:UInt64(frame),timeline:sequence,live:&live,camera:&camera,
                                allowPartial:true,hdr:t.base,storedDepth:targets.depth,tensor:originalTensor,
                                splitGuides:[t.guides.normalRoughness,t.guides.diffuse,t.guides.specular,t.guides.modulationDepth])
                            if drew {
                                stageTrace?.record(command, [
                                    ("ray.base", t.base), ("ray.normalRoughness", t.guides.normalRoughness),
                                    ("ray.diffuse", t.guides.diffuse), ("ray.specular", t.guides.specular),
                                    ("ray.modulationDepth", t.guides.modulationDepth)
                                ])
                            }
                            return drew"""),
    ("""            finalDistance = targets.meshDistance
            // Keep the existing fallback paths""",
     """            try stageTrace?.copy(command, [("resolve.hdr", targets.hdr)])
            finalDistance = targets.meshDistance
            // Keep the existing fallback paths"""),
    ("""        var sceneHDR = targets.hdr
        if showMesh""",
     """        try stageTrace?.copy(command, [
            ("glass.hdr", targets.hdr), ("glass.focus", focusDistance ?? finalDistance),
            ("glass.distance", finalDistance)
        ])
        var sceneHDR = targets.hdr
        if showMesh"""),
    ("""        if !showMesh || !showParticles {
            particleStatus = .disabled""",
     """        try stageTrace?.copy(command, [("pre-particles.hdr", sceneHDR)])
        if !showMesh || !showParticles {
            particleStatus = .disabled"""),
    ("""        var postWords = [UInt32](repeating: 0, count: Int(TaipeiPostWordCount))""",
     """        try stageTrace?.copy(command, [("particles.hdr", sceneHDR)])
        var postWords = [UInt32](repeating: 0, count: Int(TaipeiPostWordCount))"""),
    ("""        taipeiComposite(UInt32(width), UInt32(height), seconds, reveal, &postWords)""",
     """        try stageTrace?.copy(command, targets.bloom.enumerated().map { ("bloom.\\($0.offset)", $0.element) })
        taipeiComposite(UInt32(width), UInt32(height), seconds, reveal, &postWords)"""),
]
for before, after in edits:
    if swift.count(before) != 1:
        raise ValueError(f"Expected one insertion point: {before}")
    swift = swift.replace(before, after)
pipeline.write_text(swift)


overlay = checkout / "platform/mac-film-ray-overlay/RayOverlay.mm"
assert not overlay.is_symlink() and overlay.resolve().is_relative_to(checkout)
cpp = overlay.read_text()
includes = "#include <cstdlib>"
anchor = "        return {true, s.authoredOpaque.size()"
if cpp.count(includes) != 1 or cpp.count(anchor) != 1:
    raise ValueError("Unexpected ray overlay")
cpp = cpp.replace(includes, includes + "\n#include <CommonCrypto/CommonDigest.h>")
cpp = cpp.replace(anchor, r'''        if (const char *path = getenv("BOO_STAGE_INPUT_RECEIPT")) {
            auto digest = [](const void *bytes, size_t length) -> NSString* {
                unsigned char hash[CC_SHA256_DIGEST_LENGTH];
                ok(length <= UINT32_MAX, "Cannot hash ray input of this size");
                CC_SHA256(bytes, CC_LONG(length), hash);
                return [[NSData dataWithBytes:hash length:sizeof hash] base64EncodedStringWithOptions:0];
            };
            NSMutableDictionary *inputs = [@{
                @"scene": digest(&scene, sizeof scene),
                @"instances": digest(s.sceneInstances.contents, s.sceneInstances.length),
                @"opaqueBatches": digest(s.authoredOpaque.data(), s.authoredOpaque.size() * sizeof(OpaqueDraw)),
                @"cityBatches": digest(s.cityOpaque.data(), s.cityOpaque.size() * sizeof(OpaqueDraw)),
                @"instancesCount": @(s.origins.size()),
                @"policyPrefersIntersection": @(s.prefersIntersection)
            } mutableCopy];
            if (s.buildDescriptors)
                inputs[@"descriptors"] = digest(s.buildDescriptors.contents, s.buildDescriptors.length);
            NSData *data = [NSJSONSerialization dataWithJSONObject:inputs options:0 error:nil];
            ok([data writeToFile:@(path) atomically:YES], "Failed to report ray input hashes");
        }
''' + anchor)
overlay.write_text(cpp)

entry = checkout / "platform/mac-film-quality-sweep/main.swift"
assert not entry.is_symlink() and entry.resolve().is_relative_to(checkout)
source = entry.read_text()
entry.write_text(source[:source.index("func compareUsage(")] + (here / "main.swift.inc").read_text())
