        if(exporting){std::filesystem::path dir(exportDir);
            stageTexture(cb,hdr,8,dir/"metal-0.rgba16f");stageTexture(cb,split->normalRoughness,8,dir/"metal-2.rgba16f");stageTexture(cb,split->diffuse,8,dir/"metal-3.rgba16f");stageTexture(cb,split->specular,8,dir/"metal-4.rgba16f");stageTexture(cb,split->modulationDepth,16,dir/"metal-5.rgba32u");}
