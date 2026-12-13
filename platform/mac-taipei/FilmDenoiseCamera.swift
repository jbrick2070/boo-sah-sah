import simd

/// Column-vector matrices for MTLFXTemporalDenoisedScalerBase. Match the
/// jittered depth attachment produced by m2_mesh.hlsl and FilmMotion.metal.
struct FilmDenoiseCamera {
    let worldToViewMatrix, viewToClipMatrix: simd_float4x4

    private static func xyz(_ value: (Float, Float, Float)) -> SIMD3<Float> {
        SIMD3(value.0, value.1, value.2)
    }

    init(_ scene: BooFilmSceneConstants) {
        let eye = Self.xyz(scene.eye), r = Self.xyz(scene.right)
        let u = Self.xyz(scene.up), f = Self.xyz(scene.forward)
        worldToViewMatrix = simd_float4x4(columns: (
            SIMD4(r.x, u.x, f.x, 0),
            SIMD4(r.y, u.y, f.y, 0),
            SIMD4(r.z, u.z, f.z, 0),
            SIMD4(-dot(r, eye), -dot(u, eye), -dot(f, eye), 1)
        ))

        // Metal NDC has +Y up, +Z forward and depth in [0, 1]. The scene
        // already converted the top-left pixel jitter to NDC, including Y.
        let fy = 1 / tan(scene.fov * 0.5)
        let near: Float = 0.1, far: Float = 3200
        let q = far / (far - near)
        viewToClipMatrix = simd_float4x4(columns: (
            SIMD4(fy / scene.aspect, 0, 0, 0),
            SIMD4(0, fy, 0, 0),
            SIMD4(scene.jitter.0, scene.jitter.1, q, 1),
            SIMD4(0, 0, -near * q, 0)
        ))
    }

    /// Gate only. Construct rays from known unjittered screen locations and
    /// compare their projected NDC and depth with an independent pixel shift.
    @discardableResult
    func verify(_ scene: BooFilmSceneConstants, jitter: SIMD2<Float>) throws -> Float {
        let width = Float(scene.width), height = Float(scene.height)
        let r = Self.xyz(scene.right), u = Self.xyz(scene.up), f = Self.xyz(scene.forward)
        guard width > 0, height > 0, abs(dot(cross(r, u), f) - 1) < 2e-5 else {
            throw PreviewError("Invalid denoiser camera basis or viewport")
        }
        let shift = SIMD2(2 * jitter.x / width, -2 * jitter.y / height)
        var maximum: Float = 0
        func check(_ view: SIMD4<Float>, _ xy: SIMD2<Float>, _ z: Float) throws {
            let clip = viewToClipMatrix * view
            let expectedZ = Float((1 - 0.1 / Double(z)) / (1 - 0.1 / 3200))
            let expected = SIMD4(xy.x + shift.x, xy.y + shift.y, expectedZ, 1)
            var actual = clip / clip.w
            actual.w = clip.w / z
            let error = abs(actual - expected)
            guard error.x <= 2e-5, error.y <= 2e-5, error.z <= 2e-5, error.w <= 2e-5 else {
                throw PreviewError("Denoiser camera projection mismatch at Z=\(z): \(error)")
            }
            maximum = max(maximum, error.max())
        }
        // Test clipping in view space to avoid subtracting a distant camera
        // origin from points only 0.1 units away in single precision.
        for z: Float in [0.1, 3200] { try check(SIMD4(0, 0, z, 1), .zero, z) }
        let eye = Self.xyz(scene.eye), d = max(8, length(eye))
        let ty = Float(tan(Double(scene.fov) * 0.5)), tx = ty * width / height
        for xy: SIMD2<Float> in [.zero, SIMD2(-0.85, 0.2), SIMD2(0.4, -0.7)] {
            let ray = f + r * (tx * xy.x) + u * (ty * xy.y)
            let world = SIMD4(eye + d * ray, 1)
            try check(worldToViewMatrix * world, xy, d)
        }
        return maximum
    }
}
