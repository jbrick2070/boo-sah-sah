// Inside OriginalOpaqueRenderer's implementation. No duplicate BTEX maps or CPU catalog.
- (FilmRayPass*)newOriginalRayPassWithRasterDirectory:(NSURL*)raster rayDirectory:(NSURL*)ray error:(NSError**)error {
    macfilm::rays::Materials m{_textures,_samplers,_counter,_dummy,_dummy};
    return [[FilmRayPass alloc]initWithCatalog:_catalog device:_device materials:m raster:raster rays:ray assetRoot:_assetRoot cityMotion:(_sourceCityMotionEnabled && _cityMotion != nullptr) error:error];
}
