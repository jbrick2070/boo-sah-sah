// Re-run the original translated functions on the atlas and compare every lane with
// the separate, single-material geometry packer previously cross-checked on DXR.
void alphaCheck(GPU &gpu, const Snapshot &s, fs::path work, unsigned mat) {
    auto pack = work / ("cut" + std::to_string(mat)), libs = work / "out";
    auto b = read<unsigned char>(pack / "slice.bin");
    ok(b.size() > 20, "Missing source BC7");
    uint32_t v[5];
    memcpy(v, b.data(), 20);
    ok(v[4] == mat, "BC7 slice");
    auto td = [MTLTextureDescriptor new];
    td.textureType = MTLTextureType2DArray;
    td.pixelFormat = MTLPixelFormatBC7_RGBAUnorm_sRGB;
    td.width = v[0];
    td.height = v[1];
    td.arrayLength = v[2];
    td.mipmapLevelCount = v[3];
    td.usage = MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;
    auto tex = [gpu.d newTextureWithDescriptor:td];
    ok(tex, "Cannot allocate alpha array");
    size_t off = 20;
    for (unsigned i = 0; i < v[3]; i++) {
        unsigned w = std::max(1u, v[0] >> i), h = std::max(1u, v[1] >> i), row = (w + 3) / 4 * 16,
                 n = row * ((h + 3) / 4);
        ok(off + n <= b.size(), "Invalid BC7 level");
        [tex replaceRegion:MTLRegionMake2D(0, 0, w, h)
               mipmapLevel:i
                     slice:mat
                 withBytes:b.data() + off
               bytesPerRow:row
             bytesPerImage:n];
        off += n;
    }
    auto sd = [MTLSamplerDescriptor new];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.mipFilter = MTLSamplerMipFilterLinear;
    sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat;
    sd.maxAnisotropy = 16;
    auto samp = [gpu.d newSamplerStateWithDescriptor:sd];
    auto rays = read<Input>(pack / "rays.bin");
    auto in = [gpu.d newBufferWithBytes:rays.data()
                                 length:rays.size() * sizeof(Input)
                                options:MTLResourceStorageModeShared];
    NSDictionary *slots = [NSJSONSerialization
        JSONObjectWithData:[NSData dataWithContentsOfFile:@((libs / "slots.json").c_str())]
                   options:0
                     error:nullptr];
    ok(slots, "No reflected ABI");
    for (NSString *name in @[ @"CSAmbient", @"CSShadow" ]) {
        auto ps = gpu.pipeline(libs / (std::string(name.UTF8String) + ".metallib"), name);
        auto out = [gpu.d newBufferWithLength:rays.size() * 4 options:MTLResourceStorageModeShared];
        auto cb = [gpu.q commandBuffer];
        auto en = [cb computeCommandEncoder];
        [en setComputePipelineState:ps];
        s.declareResidency(en);
        NSDictionary *abi = slots[name];
        auto slot = [&](NSString *k) {
            ok(abi[k] != nil, k.UTF8String);
            return [abi[k][1] unsignedIntegerValue];
        };
        [en setAccelerationStructure:s.scene atBufferIndex:slot(@"scene")];
        NSDictionary *bufs = @{
            @"observed" : out,
            @"inputRays" : in,
            @"vertices" : s.vertices,
            @"indices" : s.indices,
            @"sceneInstances" : s.sceneInstances,
            @"meshFirstIndices" : s.meshFirstIndices
        };
        for (NSString *k in bufs)
            if (abi[k])
                [en setBuffer:bufs[k] offset:0 atIndex:slot(k)];
        if (abi[@"anisoWrap"]) {
            [en setTexture:tex atIndex:slot(@"gAlbedoAlphaTex")];
            [en setSamplerState:samp atIndex:slot(@"anisoWrap")];
        }
        gpu.end(en, cb, rays.size());
        auto ref = read<float>(pack / ("metal-" + std::string(name.UTF8String) + "-1.bin"));
        auto cpu = read<float>(pack / "cpu-CSAmbient-1.bin");
        ok(ref.size() == rays.size() && ref.size() == cpu.size(), "Expected rays");
        auto val = (float *)out.contents;
        float err = 0;
        unsigned hits = 0;
        for (size_t i = 0; i < ref.size(); i++) {
            ok(std::isfinite(val[i]) && ((val[i] > 0) == (ref[i] > 0)),
               "Shader hit mask differs from previous GPU fixture");
            err = std::max(err, std::abs(val[i] - ref[i]));
            hits += val[i] > 0;
            if ([name isEqual:@"CSAmbient"])
                ok((val[i] > 0) == (cpu[i] > 0) && std::abs(val[i] - cpu[i]) < .00002,
                   "Independent CPU geometry mismatch");
        }
        ok(err < .000002, "Shader value mismatch");
        unsigned expected =
            [name isEqual:@"CSShadow"] ? (mat == 29 ? 332 : 94) : (mat == 29 ? 340 : 132);
        ok(hits == expected, "Recorded RTX reference count mismatch");
        printf("source=%s material=%u rays=%zu hits=%u referenceMaxError=%.8g\n", name.UTF8String, mat,
               rays.size(), hits, err);
    }
}
