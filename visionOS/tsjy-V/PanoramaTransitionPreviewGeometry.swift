#if DEBUG
import simd

/// An explicitly selected geometric fixture for inspecting the native shader.
/// It does not read the simulator room or claim to reconstruct the user's space.
nonisolated enum PanoramaTransitionPreviewGeometry {
    static func capture(around pose: simd_float4x4) -> SpatialScanCapture {
        var triangles: [SpatialScanTriangle] = []
        func world(_ local: SIMD3<Float>) -> SIMD3<Float> {
            let value = pose * SIMD4(local.x, local.y, local.z, 1)
            return SIMD3(value.x, value.y, value.z)
        }
        func panel(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>,
                   edge: Float = 0.95) {
            triangles.append(.init(a: world(a), b: world(b), c: world(c), edgeWeights: [edge, edge, 0]))
            triangles.append(.init(a: world(a), b: world(c), c: world(d), edgeWeights: [0, edge, edge]))
        }
        func box(center: SIMD3<Float>, size: SIMD3<Float>) {
            let lo = center - size / 2, hi = center + size / 2
            panel([lo.x, lo.y, lo.z], [hi.x, lo.y, lo.z], [hi.x, hi.y, lo.z], [lo.x, hi.y, lo.z])
            panel([hi.x, lo.y, hi.z], [lo.x, lo.y, hi.z], [lo.x, hi.y, hi.z], [hi.x, hi.y, hi.z])
            panel([lo.x, lo.y, hi.z], [lo.x, lo.y, lo.z], [lo.x, hi.y, lo.z], [lo.x, hi.y, hi.z])
            panel([hi.x, lo.y, lo.z], [hi.x, lo.y, hi.z], [hi.x, hi.y, hi.z], [hi.x, hi.y, lo.z])
            panel([lo.x, hi.y, lo.z], [hi.x, hi.y, lo.z], [hi.x, hi.y, hi.z], [lo.x, hi.y, hi.z])
            panel([lo.x, lo.y, hi.z], [hi.x, lo.y, hi.z], [hi.x, lo.y, lo.z], [lo.x, lo.y, lo.z])
        }
        // Room envelope. Coordinates are relative to the fixture's entry eye.
        panel([-3, -1.6, -4.5], [3, -1.6, -4.5], [3, 1.5, -4.5], [-3, 1.5, -4.5])
        panel([-3, -1.6, 2.4], [-3, -1.6, -4.5], [-3, 1.5, -4.5], [-3, 1.5, 2.4])
        panel([3, -1.6, -4.5], [3, -1.6, 2.4], [3, 1.5, 2.4], [3, 1.5, -4.5])
        panel([-3, -1.6, 2.4], [3, -1.6, 2.4], [3, -1.6, -4.5], [-3, -1.6, -4.5])
        panel([-3, 1.5, -4.5], [3, 1.5, -4.5], [3, 1.5, 2.4], [-3, 1.5, 2.4])
        panel([3, -1.6, 2.4], [-3, -1.6, 2.4], [-3, 1.5, 2.4], [3, 1.5, 2.4])
        // Window mullions on the left wall remain recognizable as thin lines.
        for z: Float in [-3.9, -2.9, -1.9, -0.9] {
            box(center: [-2.96, 0.35, z], size: [0.035, 1.85, 0.035])
        }
        for y: Float in [-0.575, 1.275] {
            box(center: [-2.96, y, -2.4], size: [0.035, 0.035, 3.05])
        }
        // A table and four slim legs establish a foreground spatial landmark.
        box(center: [-0.35, -0.82, -2.3], size: [1.85, 0.07, 1.0])
        for x: Float in [-1.12, 0.42] {
            for z: Float in [-2.67, -1.93] {
                box(center: [x, -1.23, z], size: [0.055, 0.75, 0.055])
            }
        }
        // Open shelving on the right, with books/boxes of varied heights.
        for x: Float in [1.3, 2.45] {
            box(center: [x, -0.25, -3.85], size: [0.045, 2.6, 0.42])
        }
        for y: Float in [-1.5, -0.86, -0.22, 0.42, 1.06] {
            box(center: [1.875, y, -3.85], size: [1.2, 0.04, 0.42])
        }
        for i in 0..<7 {
            let height: Float = 0.24 + Float(i % 3) * 0.055
            box(center: [1.5 + Float(i) * 0.105, -0.84 + height / 2, -3.78],
                size: [0.065, height, 0.18])
        }
        // A low cabinet and back-wall inset supply distinct rectangular silhouettes.
        box(center: [-0.45, -1.25, -4.1], size: [1.9, 0.6, 0.48])
        box(center: [-0.45, 0.35, -4.46], size: [1.35, 0.85, 0.035])
        return .init(points: SpatialScanPoints.sample(triangles, around: pose), headTransform: pose,
                     usesRoomGeometry: false, notice: "模拟房间几何 · 非真实空间扫描")
    }
}
#endif
