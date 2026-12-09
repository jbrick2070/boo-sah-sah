#!/usr/bin/env python3
"""Try one certified fallback part replacement in a private render graph."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[2]
work = Path(sys.argv[1]).resolve()
checkout = work / "checkout"
checkout.mkdir(parents=True)
patches = {}


def replace(path, old, new):
    source = patches.get(path) or (root / path).read_text()
    if source.count(old) != 1:
        raise ValueError(f"Changed replacement anchor in {path}: {old!r}")
    patches[path] = source.replace(old, new, 1)


mesh_header = "platform/mac-film-mesh/FilmMeshRenderer.h"
replace(mesh_header, "@property(nonatomic, readonly) BOOL taipeiPoolReplaceable;",
        "@property(nonatomic, readonly) BOOL taipeiPoolReplaceable;\n"
        "@property(nonatomic) BOOL forceNeutralIrisForTesting;")
mesh = "platform/mac-film-mesh/FilmMeshRenderer.mm"
replace(mesh, "uniform.rows,_sharedCamera ? _sharedIrisAngle : .5f);",
        "uniform.rows,(_sharedCamera && !self.forceNeutralIrisForTesting) ? _sharedIrisAngle : .5f);")

# An offscreen control reproduces the old solid-mask behavior without
# exposing the bypass in the player. All regular draws take the new coverage.
# Keep both include parents real so relative includes do not traverse the
# original checkout through a mirrored directory symlink.
ray_shadow = "platform/mac-film-ray-shadow/FilmRayShadow.metal"
patches[ray_shadow] = (root / ray_shadow).read_text()
replace("platform/mac-shadow-material-probe/DirectAmbient.metal",
        "if (!filmAlbedoCovered(in, albedo) || distance",
        "if ((!(u.materialOptions & 0x80000000u) && !filmAlbedoCovered(in, albedo)) || distance")
mesh_metal = "platform/mac-film-mesh/FilmMesh.metal"
replace(mesh_metal, "if (!filmAlbedoCovered(in, albedo)) discard_fragment();",
        "if (!(u.materialOptions & 0x80000000u) && !filmAlbedoCovered(in, albedo)) discard_fragment();")
replace(mesh_metal, "if (!filmAlbedoCovered(in, albedo) || distance",
        "if ((!(u.materialOptions & 0x80000000u) && !filmAlbedoCovered(in, albedo)) || distance")
graph = "platform/mac-film-integration/FilmPipeline.swift"
replace(graph, "    var failSourcePoolForTesting = false", """    var failSourcePoolForTesting = false
    var comparePart7 = false
    var useNeutralIrisForTesting = false
    var useSolidCutoutsForTesting = false
    var failPart7 = false
    var depthReceipt: MTLBuffer?
    var rayBaseReceipt: MTLBuffer?
    func certifyPart7ForTesting(corrupt: Bool) {
        guard var vertices = mesh.taipeiDepthVertices(), !vertices.isEmpty else { return }
        if corrupt { vertices[0] ^= 1 }
        originalOpaque?.certifyTaipeiDepth(fallbackVertices: vertices)
    }
    var part7Result: String {
        if originalTaipeiDepthReplaced { return "source" }
        return originalOpaqueStatus.contains("source depth draw failed") ? "restored" : "retained"
    }""")
replace(graph, "replaceTaipeiDepth = ready && route", "replaceTaipeiDepth = comparePart7 && ready && route")
replace(graph, "            mesh.encode(base, seconds: seconds, aspect:",
        "            mesh.forceNeutralIrisForTesting = useNeutralIrisForTesting\n"
        "            mesh.encode(base, seconds: seconds, aspect:")
replace(graph, "mesh.encode(base, seconds: seconds, aspect: Float(width)/Float(height), materialOptions:7,",
        "mesh.encode(base, seconds: seconds, aspect: Float(width)/Float(height), materialOptions:useSolidCutoutsForTesting ? 0x80000007 : 7,")
replace(graph, "if replaceTaipeiDepth && originalOpaque.opaqueTaipeiDepthDrawCount != 1 {",
        "if replaceTaipeiDepth && (originalOpaque.opaqueTaipeiDepthDrawCount != 1 || failPart7) {")
replace(graph, "meshPass.depthAttachment.storeAction = (useGlass || useOriginalDiagnostic) ? .store : .dontCare",
        "meshPass.depthAttachment.storeAction = (useGlass || useOriginalDiagnostic || depthReceipt != nil) ? .store : .dontCare")
replace(graph, "#if BOO_ORIGINAL_RAY_OVERLAY\n            if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionSolidPackets > 0", """
            if let capture = depthReceipt {
                let stride = ((width * 4 + 255) / 256) * 256
                guard capture.length == stride * height, let blit = command.makeBlitCommandEncoder() else {
                    throw PreviewError("Exact depth comparison receipt unavailable")
                }
                blit.copy(from: targets.depth, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                          sourceSize: MTLSize(width: width, height: height, depth: 1),
                          to: capture, destinationOffset: 0, destinationBytesPerRow: stride,
                          destinationBytesPerImage: stride * height)
                blit.endEncoding()
            }
#if BOO_ORIGINAL_RAY_OVERLAY
            if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionSolidPackets > 0""")
replace(graph, """                            ray.encode(afterSourceOpaque:command,sample:UInt64(frame),timeline:sequence,live:&live,camera:&camera,
                                allowPartial:true,hdr:t.base,storedDepth:targets.depth,tensor:originalTensor,
                                splitGuides:[t.guides.normalRoughness,t.guides.diffuse,t.guides.specular,t.guides.modulationDepth])""", """                            let encoded = ray.encode(afterSourceOpaque:command,sample:UInt64(frame),timeline:sequence,live:&live,camera:&camera,
                                allowPartial:true,hdr:t.base,storedDepth:targets.depth,tensor:originalTensor,
                                splitGuides:[t.guides.normalRoughness,t.guides.diffuse,t.guides.specular,t.guides.modulationDepth])
                            if encoded, let capture = rayBaseReceipt {
                                let stride = ((width * 8 + 255) / 256) * 256
                                guard capture.length == stride * height, let blit = command.makeBlitCommandEncoder() else {
                                    throw PreviewError("Ray coverage receipt unavailable")
                                }
                                blit.copy(from: t.base, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                                          sourceSize: MTLSize(width: width, height: height, depth: 1),
                                          to: capture, destinationOffset: 0, destinationBytesPerRow: stride,
                                          destinationBytesPerImage: stride * height)
                                blit.endEncoding()
                            }
                            return encoded""")

replace("platform/mac-film-quality-sweep/run.sh", "for sec in 32 86 105 148 154 175 196 250 298 350;",
        "for sec in 32 86 105 148 154 175 196 197 250 298 350;")
entry = "platform/mac-film-quality-sweep/main.swift"
source = (root / entry).read_text()
patches[entry] = source[:source.index("func run(_ w:Int")] + Path(__file__).with_name("replacement.swift.inc").read_text()


def mirror(source, target):
    for child in source.iterdir():
        if child.name == ".git":
            continue
        relative = child.relative_to(root).as_posix()
        dest = target / child.name
        if relative in patches:
            dest.write_text(patches[relative])
        elif any(path.startswith(relative + "/") for path in patches):
            dest.mkdir()
            mirror(child, dest)
        else:
            dest.symlink_to(child, target_is_directory=child.is_dir())


mirror(root, checkout)
