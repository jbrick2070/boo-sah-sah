# Source from the repository root. No objects or compiler defines are added
# unless the build requests the original ray overlay.
ray_swift_flags=()
ray_cpp_flags=()
ray_objects=()
if [[ "${BOO_BUILD_ORIGINAL_RAYS:-0}" == 1 ]]; then
    ray_swift_flags=(-D BOO_ORIGINAL_RAY_OVERLAY -Xcc -DBOO_ORIGINAL_RAY_OVERLAY)
    ray_swift_flags+=(platform/mac-film-history/History.swift platform/mac-film-ray-resolve/SourceRayResolve.swift platform/mac-film-ray-resolve/GraphSourceRayResolve.swift)
    ray_cpp_flags=(-DBOO_ORIGINAL_RAY_OVERLAY)
    for source in platform/mac-film-ray-{atlas/RayAtlas,vehicles/Vehicles,parcel/Parcel,coordinator/Coordinator,overlay/RayOverlay,overlay/FilmRayPass}.mm; do
        object="$build/$(basename "${source%.mm}").o"
        xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude -c "$source" -o "$object"
        ray_objects+=("$object")
    done
fi
