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
        "@property(nonatomic) BOOL forceNeutralIrisForTesting;\n"
        "- (NSData * _Nullable)orderedPart7Vertices;")
mesh = "platform/mac-film-mesh/FilmMeshRenderer.mm"
replace(mesh, "- (BOOL)taipeiPoolReplaceable { return _taipeiPoolReplaceable; }", """- (BOOL)taipeiPoolReplaceable { return _taipeiPoolReplaceable; }
- (NSData *)orderedPart7Vertices {
    const auto first = std::find_if(_taipeiSubmeshes.begin(), _taipeiSubmeshes.end(), [](const auto& part) { return part.part == 7; });
    if (first == _taipeiSubmeshes.end() || first->material != 1 || first->indexCount == 0 ||
        std::any_of(first + 1, _taipeiSubmeshes.end(), [](const auto& p) { return p.part == 7; }) ||
        uint64_t(first->firstIndex) + first->indexCount > _taipeiIndices.length / sizeof(uint32_t)) return nil;
    const auto* vertices = static_cast<const boo::BmeshVertex*>(_taipeiVertices.contents);
    const auto* indices = static_cast<const uint32_t*>(_taipeiIndices.contents);
    if (!vertices || !indices) return nil;
    NSMutableData *ordered = [NSMutableData dataWithCapacity:first->indexCount * sizeof(boo::BmeshVertex)];
    for (size_t i = 0; i < first->indexCount; ++i) {
        const auto vertex = indices[first->firstIndex + i];
        if (vertex >= _taipeiVertices.length / sizeof(boo::BmeshVertex)) return nil;
        [ordered appendBytes:&vertices[vertex] length:sizeof(boo::BmeshVertex)];
    }
    return ordered;
}""")
replace(mesh, "            if ((sceneOptions&131072u) && part.part==1 && part.material==7) continue;",
        """            if ((sceneOptions&131072u) && part.part==1 && part.material==7) continue;
            if ((sceneOptions&262144u) && part.part==7 && part.material==1) continue;""")

replace(mesh, "uniform.rows,_sharedCamera ? _sharedIrisAngle : .5f);",
        "uniform.rows,(_sharedCamera && !self.forceNeutralIrisForTesting) ? _sharedIrisAngle : .5f);")

header = "platform/mac-film-original-graph/OriginalOpaqueRenderer.h"
original = "platform/mac-film-original-graph/OriginalOpaqueRenderer.mm"
replace(header, "unresolvedCount, opaqueTaipeiPoolPacketCount;",
        """unresolvedCount, opaqueTaipeiPoolPacketCount, exactPart7Draws;
- (BOOL)canReplaceTaipeiPart7AtSeconds:(float)seconds geometry:(NSData *)geometry;""")
replace(original, "_unresolvedCount, _opaqueTaipeiPoolPacketCount;",
        "_unresolvedCount, _opaqueTaipeiPoolPacketCount, _exactPart7Draws;")
replace(original, "- (BOOL)canReplaceTaipeiPoolAtSeconds:", """- (NSUInteger)exactPart7Draws { return _exactPart7Draws; }
- (BOOL)canReplaceTaipeiPart7AtSeconds:(float)seconds geometry:(NSData *)geometry {
    if (![OriginalOpaqueRenderer supportsSeconds:seconds] || !macfilm::taipeiPartActive(7, seconds) ||
        !boo::scene::sourceFullFilmPartActive(2, 7, seconds)) return NO;
    for (size_t i = 0; i < _catalog->meshes().size(); ++i) {
        const auto& mesh = _catalog->meshes()[i];
        if (mesh.name != "taipei_101_hero" || mesh.data.sourcePayloadCrc != 0x252bd557u) continue;
        const auto& submeshes = mesh.data.submeshes;
        const auto first = std::find_if(submeshes.begin(), submeshes.end(), [](const auto& p) { return p.part == 7; });
        if (first == submeshes.end() || first->material != 1 || first->indexCount == 0 ||
            std::any_of(first + 1, submeshes.end(), [](const auto& p) { return p.part == 7; })) return NO;
        if (i >= _vertices.count || i >= _indices.count || i >= _firstIndices.count ||
            geometry.length != first->indexCount * sizeof(boo::BmeshVertex) ||
            uint64_t(first->firstIndex) + first->indexCount > mesh.data.indices.size()) return NO;
        const auto* expected = static_cast<const boo::BmeshVertex*>(geometry.bytes);
        for (size_t j = 0; j < first->indexCount; ++j) {
            const auto vertex = mesh.data.indices[first->firstIndex + j];
            if (vertex >= mesh.data.vertices.size() ||
                std::memcmp(&mesh.data.vertices[vertex], &expected[j], sizeof(boo::BmeshVertex))) return NO;
        }
        return YES;
    }
    return NO;
}
- (BOOL)canReplaceTaipeiPoolAtSeconds:""")
replace(original, "_opaqueTaipeiPoolPacketCount=0;_sourceWetnessActive", "_opaqueTaipeiPoolPacketCount=_exactPart7Draws=0;_sourceWetnessActive")
replace(original, "            draws.push_back(&p);", """            if (!glass && !diagnostic && p.kit == 2 && p.part == 7 && p.material == 1 &&
                p.world && _catalog->meshes().at(p.mesh).name == "taipei_101_hero" &&
                _catalog->meshes().at(p.mesh).data.sourcePayloadCrc == 0x252bd557u) {
                const auto& sub = _catalog->meshes().at(p.mesh).data.submeshes.at(p.submesh);
                const auto placement = macfilm::taipeiPlacement(seconds);
                const float position[] { placement.x, placement.y, placement.z };
                float rows[12];
                boo::writeModelTransform(rows, position, 0, 0, 0, placement.scale);
                if (sub.part == p.part && sub.material == p.material && sub.indexCount == p.indexCount &&
                    sub.firstIndex == p.firstIndex && std::equal(rows, rows+12, p.world->begin()))
                    ++_exactPart7Draws;
            }
            draws.push_back(&p);""")

graph = "platform/mac-film-integration/FilmPipeline.swift"
replace(graph, "    var failSourcePoolForTesting = false", """    var failSourcePoolForTesting = false
    var comparePart7 = false
    var useNeutralIrisForTesting = false
    var failPart7 = false
    var corruptPart7 = false
    var part7Result = "retained"
    var depthReceipt: MTLBuffer?
    var rayBaseReceipt: MTLBuffer?""")
replace(graph, "        let replaceTaipeiPool = showMesh", """        part7Result = "retained"
        var replacePart7 = false
        if comparePart7 && shared != nil && showMesh && useOriginalDiagnostic && originalDistance != nil &&
            route != .orbital && route != .shanghaiSky, var geometry = mesh.orderedPart7Vertices(), !geometry.isEmpty {
            if corruptPart7 { geometry[0] ^= 1 }
            replacePart7 = originalOpaque?.canReplaceTaipeiPart7(atSeconds: seconds, geometry: geometry) ?? false
        }
        let replaceTaipeiPool = showMesh""")
replace(graph, "            mesh.encode(base, seconds: seconds, aspect:",
        "            mesh.forceNeutralIrisForTesting = useNeutralIrisForTesting\n"
        "            mesh.encode(base, seconds: seconds, aspect:")
replace(graph, "(replaceTaipeiPool ? 131072 : 0), sceneDistance:",
        "(replaceTaipeiPool ? 131072 : 0) | (replacePart7 ? 262144 : 0), sceneDistance:")
replace(graph, "                        sourceOpaqueEncoded = true", """                        if replacePart7 {
                            guard originalOpaque.exactPart7Draws == 1 && !failPart7 else { throw PreviewError("Exact Taipei part 7 draw could not be verified") }
                            part7Result = "source"
                        }
                        sourceOpaqueEncoded = true""")
replace(graph, "                        if replaceTaipeiPool {\n                            encoder.endEncoding()", """                        if replaceTaipeiPool || replacePart7 {
                            encoder.endEncoding()""")
replace(graph, '                            originalOpaqueStatus="Fallback: source pool draw failed;',
        '                            if replacePart7 { part7Result = "restored" }\n                            originalOpaqueStatus="Fallback: source duplicate draw failed;')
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
