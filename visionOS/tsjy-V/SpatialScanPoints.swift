import ARKit
import Foundation
import Metal
import simd

/// Two float4 values keep the CPU/Metal layout at 32 bytes.
nonisolated struct SpatialScanPoint: Sendable {
    var positionSeed: SIMD4<Float>
    /// xyz is the surface normal; w is geometric edge emphasis in 0...1.
    var normal: SIMD4<Float>
}

nonisolated struct SpatialScanCapture: Sendable {
    var points: [SpatialScanPoint]
    var headTransform: simd_float4x4
    var usesRoomGeometry: Bool
    var notice: String?
}

/// A triangle's edge weights refer to AB, BC and CA. Coplanar internal edges are zero.
nonisolated struct SpatialScanTriangle: Sendable {
    var a: SIMD3<Float>
    var b: SIMD3<Float>
    var c: SIMD3<Float>
    var edgeWeights = SIMD3<Float>(repeating: 0)
}

nonisolated enum SpatialScanPoints {
    static let maximumCount = 96_000

    private static func random(_ value: Int) -> Float {
        var x = UInt32(truncatingIfNeeded: value) &+ 0x9e3779b9
        x ^= x >> 16; x &*= 0x85ebca6b
        x ^= x >> 13; x &*= 0xc2b2ae35
        x ^= x >> 16
        return Float(x & 0x00ffffff) / Float(0x01000000)
    }

    static func sample(_ anchors: [MeshAnchor], around head: simd_float4x4) -> [SpatialScanPoint] {
        let eye = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        var surfaces: [SpatialScanTriangle] = []
        // Decode every selected chunk before distributing the point budget. A nearby
        // floor chunk must not consume the budget before walls/furniture are visited.
        let sorted = anchors.sorted {
            simd_distance(SIMD3($0.originFromAnchorTransform.columns.3.x, $0.originFromAnchorTransform.columns.3.y, $0.originFromAnchorTransform.columns.3.z), eye)
            < simd_distance(SIMD3($1.originFromAnchorTransform.columns.3.x, $1.originFromAnchorTransform.columns.3.y, $1.originFromAnchorTransform.columns.3.z), eye)
        }
        for anchor in sorted.prefix(32) {
            if Task.isCancelled { return [] }
            let geometry = anchor.geometry, vertices = geometry.vertices, faces = geometry.faces
            guard vertices.format == .float3, faces.primitive == .triangle,
                  faces.bytesPerIndex == 2 || faces.bytesPerIndex == 4 else { continue }
            let vertexBase = vertices.buffer.contents(), indexBase = faces.buffer.contents()
            func vertex(_ index: Int) -> SIMD3<Float>? {
                guard index >= 0, index < vertices.count else { return nil }
                let p = vertexBase.advanced(by: vertices.offset + index * vertices.stride)
                let local = SIMD4<Float>(p.loadUnaligned(as: Float.self),
                    p.loadUnaligned(fromByteOffset: 4, as: Float.self),
                    p.loadUnaligned(fromByteOffset: 8, as: Float.self), 1)
                let world = anchor.originFromAnchorTransform * local
                let value = SIMD3<Float>(world.x, world.y, world.z)
                return value.x.isFinite && value.y.isFinite && value.z.isFinite ? value : nil
            }
            func index(_ offset: Int) -> Int {
                let p = indexBase.advanced(by: offset * faces.bytesPerIndex)
                return faces.bytesPerIndex == 2
                    ? Int(p.loadUnaligned(as: UInt16.self)) : Int(p.loadUnaligned(as: UInt32.self))
            }
            var chunk: [SpatialScanTriangle] = []
            var indices: [SIMD3<Int>] = []
            let step = max(1, (faces.count + 3_999) / 4_000)
            for face in stride(from: 0, to: faces.count, by: step) {
                if face % 256 == 0 && Task.isCancelled { return [] }
                let ids = SIMD3(index(face * 3), index(face * 3 + 1), index(face * 3 + 2))
                guard let a = vertex(ids.x), let b = vertex(ids.y), let c = vertex(ids.z) else { continue }
                let distance = simd_distance((a + b + c) / 3, eye)
                guard distance > 0.35, distance < 6.5,
                      simd_length_squared(simd_cross(b - a, c - a)) > 1e-10 else { continue }
                chunk.append(.init(a: a, b: b, c: c))
                indices.append(ids)
            }
            // When subsampling a very large chunk, missing neighbours are not real
            // boundaries. Skip edge classification rather than drawing a false wire mesh.
            if step == 1 { emphasizeCreases(in: &chunk, indices: indices) }
            surfaces.append(contentsOf: chunk)
        }
        return sample(surfaces, around: head)
    }

    /// Allocates all points by projected surface area, with a modest entry-gaze
    /// preference. Sampling is global and stratified, not first-chunk-first-served.
    static func sample(_ triangles: [SpatialScanTriangle], around head: simd_float4x4,
                       count requestedCount: Int = maximumCount) -> [SpatialScanPoint] {
        let eye = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        let forward = -SIMD3<Float>(head.columns.2.x, head.columns.2.y, head.columns.2.z)
        struct Surface {
            var triangle: SpatialScanTriangle
            var normal: SIMD3<Float>
            var cumulativeWeight: Float
        }
        var surfaces: [Surface] = []
        var weight: Float = 0
        var sampledArea: Float = 0
        for triangle in triangles {
            let center = (triangle.a + triangle.b + triangle.c) / 3
            let offset = center - eye, distance = simd_length(offset)
            let cross = simd_cross(triangle.b - triangle.a, triangle.c - triangle.a)
            let twiceArea = simd_length(cross)
            guard distance.isFinite, distance > 0.35, distance < 6.5,
                  twiceArea.isFinite, twiceArea > 0.00001 else { continue }
            let direction = offset / distance, normal = cross / twiceArea
            let facing = 0.4 + 0.6 * abs(simd_dot(normal, direction))
            let gaze = 0.7 + 0.8 * max(0, simd_dot(direction, forward))
            weight += twiceArea * 0.5 * facing * gaze / max(2.0, distance * distance)
            sampledArea = min(Float(maximumCount) / 2_000, sampledArea + twiceArea * 0.5)
            surfaces.append(.init(triangle: triangle, normal: normal, cumulativeWeight: weight))
        }
        // A tiny reconstruction fragment must remain a small sample. In particular,
        // do not defeat captureScene's minimum geometry check by duplicating it 96k times.
        let areaBudget = Int(sampledArea * 2_000)
        let count = min(maximumCount, areaBudget, max(0, requestedCount))
        guard count > 0, weight > 0, weight.isFinite, !surfaces.isEmpty else { return [] }
        var result: [SpatialScanPoint] = []
        result.reserveCapacity(count)
        var selected = 0
        for i in 0..<count {
            if i % 512 == 0 && Task.isCancelled { return [] }
            let target = (Float(i) + 0.5) / Float(count) * weight
            while selected < surfaces.count - 1 && surfaces[selected].cumulativeWeight < target { selected += 1 }
            let surface = surfaces[selected], triangle = surface.triangle
            let key = i &* 131 &+ selected &* 7_919
            let u = sqrt(random(key)), v = random(key &+ 3)
            var point = triangle.a * (1 - u) + triangle.b * (u * (1 - v)) + triangle.c * (u * v)
            var edge: Float = 0
            let weights = triangle.edgeWeights
            let edgeSum = weights.x + weights.y + weights.z
            if i % 4 == 0 && edgeSum > 0 {
                let choice = random(key &+ 5) * edgeSum
                if choice < weights.x { point = simd_mix(triangle.a, triangle.b, SIMD3(repeating: v)); edge = weights.x }
                else if choice < weights.x + weights.y { point = simd_mix(triangle.b, triangle.c, SIMD3(repeating: v)); edge = weights.y }
                else { point = simd_mix(triangle.c, triangle.a, SIMD3(repeating: v)); edge = weights.z }
            }
            result.append(.init(positionSeed: SIMD4(point.x, point.y, point.z, random(key &+ 11)),
                                normal: SIMD4(surface.normal.x, surface.normal.y, surface.normal.z,
                                              min(1, max(0, edge)))))
        }
        return result
    }

    /// Dihedral angles, not triangulation, define strong feature edges. A lone
    /// edge can be a reconstruction chunk seam and receives only a weak emphasis.
    static func emphasizeCreases(in triangles: inout [SpatialScanTriangle], indices: [SIMD3<Int>]) {
        guard triangles.count == indices.count else { return }
        struct Adjacency { var normal: SIMD3<Float>; var count: Int; var crease: Float }
        var edges: [SIMD2<Int>: Adjacency] = [:]
        func key(_ a: Int, _ b: Int) -> SIMD2<Int> { SIMD2(min(a, b), max(a, b)) }
        for (triangle, ids) in zip(triangles, indices) {
            let normal = simd_normalize(simd_cross(triangle.b - triangle.a, triangle.c - triangle.a))
            for edge in [key(ids.x, ids.y), key(ids.y, ids.z), key(ids.z, ids.x)] {
                if var adjacent = edges[edge] {
                    let cosine = abs(simd_dot(adjacent.normal, normal))
                    adjacent.crease = max(adjacent.crease, min(1, max(0, (0.94 - cosine) / 0.44)))
                    adjacent.count += 1
                    edges[edge] = adjacent
                } else { edges[edge] = .init(normal: normal, count: 1, crease: 0) }
            }
        }
        for i in triangles.indices {
            let ids = indices[i]
            let keys = [key(ids.x, ids.y), key(ids.y, ids.z), key(ids.z, ids.x)]
            for j in 0..<3 {
                if let adjacent = edges[keys[j]] {
                    triangles[i].edgeWeights[j] = adjacent.count == 1 ? 0.22 : adjacent.crease
                }
            }
        }
    }

    /// An explicit fallback field, not a fabricated reconstruction of the room.
    static func surroundingField(around head: simd_float4x4, count: Int = 64_000) -> [SpatialScanPoint] {
        let origin = SIMD3<Float>(head.columns.3.x, head.columns.3.y, head.columns.3.z)
        let count = max(0, min(maximumCount, count))
        return (0..<count).map { i in
            let y = 1 - 2 * (Float(i) + 0.5) / Float(max(1, count))
            let phi = Float(i) * 2.39996323
            let r = sqrt(max(0, 1 - y * y))
            let direction = SIMD3<Float>(cos(phi) * r, y, sin(phi) * r)
            let seed = random(i), p = origin + direction * (1.8 + seed * 0.9)
            return .init(positionSeed: SIMD4(p.x, p.y, p.z, seed),
                         normal: SIMD4(-direction.x, -direction.y, -direction.z, 0))
        }
    }
}
