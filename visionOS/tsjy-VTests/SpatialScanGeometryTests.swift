import Testing
import simd
@testable import tsjy_V

struct SpatialScanGeometryTests {
    @Test func coplanarInternalEdgesDoNotBecomeRoomOutlines() {
        var triangles = [
            SpatialScanTriangle(a: [0, 0, -2], b: [1, 0, -2], c: [1, 1, -2]),
            SpatialScanTriangle(a: [0, 0, -2], b: [1, 1, -2], c: [0, 1, -2])
        ]
        SpatialScanPoints.emphasizeCreases(in: &triangles, indices: [[0, 1, 2], [0, 2, 3]])
        #expect(triangles[0].edgeWeights.z == 0)
        #expect(triangles[1].edgeWeights.x == 0)
        #expect(triangles[0].edgeWeights.x > 0 && triangles[0].edgeWeights.x < 0.3)
    }

    @Test func rightAngleCreaseGetsStrongerWeightThanMeshBoundary() {
        var triangles = [
            SpatialScanTriangle(a: [0, 0, -2], b: [1, 0, -2], c: [0, 1, -2]),
            SpatialScanTriangle(a: [1, 0, -2], b: [0, 0, -2], c: [0, 0, -3])
        ]
        SpatialScanPoints.emphasizeCreases(in: &triangles, indices: [[0, 1, 2], [1, 0, 3]])
        #expect(triangles[0].edgeWeights.x == 1)
        #expect(triangles[1].edgeWeights.x == 1)
        #expect(triangles[0].edgeWeights.y < triangles[0].edgeWeights.x)
    }

    @Test func globalBudgetCoversSeparatedSurfacesRegardlessOfOrder() {
        let left = SpatialScanTriangle(a: [-3, -1, -3], b: [-1, -1, -3], c: [-2, 1, -3])
        let right = SpatialScanTriangle(a: [1, -1, -3], b: [3, -1, -3], c: [2, 1, -3])
        let points = SpatialScanPoints.sample([left, right], around: matrix_identity_float4x4, count: 1_000)
        let reversed = SpatialScanPoints.sample([right, left], around: matrix_identity_float4x4, count: 1_000)
        #expect(points.count == 1_000)
        #expect(points.filter { $0.positionSeed.x < 0 }.count == 500)
        #expect(reversed.filter { $0.positionSeed.x < 0 }.count == 500)
        #expect(SpatialScanPoints.sample([left], around: matrix_identity_float4x4, count: -1).isEmpty)
    }

    @Test func tinyReconstructionCannotArtificiallyPassTheCaptureThreshold() {
        let fragment = SpatialScanTriangle(a: [-0.05, 0, -2], b: [0.05, 0, -2], c: [0, 0.1, -2])
        let points = SpatialScanPoints.sample([fragment], around: matrix_identity_float4x4)
        #expect(!points.isEmpty)
        #expect(points.count <= 12)
        #expect(points.count < 500)
    }

    #if DEBUG
    @Test func simulatedRoomIsExplicitBoundedAndRigidlyTransforms() {
        let local = PanoramaTransitionPreviewGeometry.capture(around: matrix_identity_float4x4)
        var transform = simd_float4x4(simd_quatf(angle: .pi / 3, axis: [0, 1, 0]))
        transform.columns.3 = [1, 0.5, -0.75, 1]
        let moved = PanoramaTransitionPreviewGeometry.capture(around: transform)
        #expect(local.points.count == SpatialScanPoints.maximumCount)
        #expect(moved.points.count == local.points.count)
        #expect(!local.usesRoomGeometry)
        #expect(local.notice?.contains("模拟") == true)
        #expect(local.points.contains { $0.normal.w > 0.9 })
        #expect(local.points.allSatisfy {
            $0.positionSeed.x.isFinite && $0.positionSeed.y.isFinite && $0.positionSeed.z.isFinite
                && (0...1).contains($0.normal.w) && abs(simd_length(SIMD3($0.normal.x, $0.normal.y, $0.normal.z)) - 1) < 0.001
        })
        // Bounds must follow the entry pose; orientation/translation do not affect validity.
        let inverse = transform.inverse
        #expect(moved.points.allSatisfy {
            let p = inverse * SIMD4($0.positionSeed.x, $0.positionSeed.y, $0.positionSeed.z, 1)
            return abs(p.x) <= 3.01 && p.y >= -1.61 && p.y <= 1.51 && p.z >= -4.51 && p.z <= 2.41
        })
    }
    #endif
}
