import CryptoKit
import Foundation
import simd

// The observations are labelled points from the packaged geometry. No camera or device I/O.
nonisolated struct AssemblyAR: Equatable {
    enum Phase: String {
        case pickup = "取片"
        case place = "安装"
    }
    struct Features: Decodable {
        let sha256: String
        let bores, seams: [SIMD3<Float>]
        static let model: Self? = {
            guard let u = Bundle.main.url(forResource: "AssemblyFeatures", withExtension: "json"),
                let data = try? Data(contentsOf: u)
            else { return nil }
            guard let features = try? JSONDecoder().decode(Self.self, from: data),
                let u = Bundle.main.url(forResource: "Assembly", withExtension: "usdz"),
                let geometry = try? Data(contentsOf: u, options: .mappedIfSafe),
                SHA256.hash(data: geometry).map({ String(format: "%02x", $0) }).joined() == features.sha256
            else { return nil }
            return features
        }()
    }
    static let feed = 3.6, carried = 8.8
    var picked = false
    var placed = false
    var occluded = false
    var candidate: Phase?
    var failed = false
    var checkpoint: Double? { !picked ? Self.feed : (!placed ? Self.carried : nil) }
    func pending(_ t: Double) -> Phase? {
        guard let checkpoint, t >= checkpoint else { return nil }
        return picked ? .place : .pickup
    }
    mutating func clearObservation() {
        candidate = nil
        failed = false
        occluded = false
    }
    mutating func seek(_ wanted: Double) -> Double {
        if wanted <= Self.feed { picked = false }
        if wanted <= Self.carried { placed = false }
        clearObservation()
        return min(wanted, checkpoint ?? wanted)
    }
    mutating func scan(_ t: Double) {
        guard let phase = pending(t) else { return }
        let features = Features.model
        candidate = (!occluded && features?.solve(phase) != nil) ? phase : nil
        failed = candidate == nil
    }
    mutating func confirm(_ t: Double) -> Bool {
        guard let p = pending(t), p == candidate, !occluded, !failed else { return false }
        if p == .pickup { picked = true } else { placed = true }
        clearObservation()
        return true
    }
    func visible(_ t: Double) -> Phase? {
        if let candidate { return candidate }
        if picked && t >= Self.feed && t < 7.5 { return .pickup }
        if placed && t >= Self.carried && t <= 21.4 { return .place }
        return nil
    }

    typealias Point = SIMD3<Float>
    static let rest = Point(4.22, 0, -1.56)
    static func stage(_ p: Point) -> Point { Point(p.x, p.z + 0.55, -p.y) * 0.05 }
    static func full(_ v: Point) -> Point { Point(v.x, -v.z, v.y) * 20 - Point(0, 0, 0.55) }
    static func apply(_ m: simd_float4x4, _ p: Point) -> Point {
        let q = m * SIMD4<Float>(p, 1)
        return Point(q.x, q.y, q.z)
    }
    struct Solution {
        let phase: Phase
        let center: Point
        let x, y, z: Point
        let landmarks: [Point]
        var angle: Float { atan2(-z.y, z.z) * 180 / .pi }
        var transform: simd_float4x4 {
            func basis(_ a: Point) -> Point { Point(a.x, a.z, -a.y) }
            let rot = simd_float3x3(columns: (basis(x), basis(z), basis(-y)))
            let d = stage(center) - rot * stage(rest)
            return simd_float4x4(
                SIMD4(rot.columns.0, 0), SIMD4(rot.columns.1, 0), SIMD4(rot.columns.2, 0), SIMD4(d, 1))
        }
        func source(_ time: Double) -> Point {
            guard let m = AssemblyMotion.demo?.matrices(at: time) else { return center }
            let p: Point = phase == .pickup ? Point(0.67, 0, -2.5) : rest
            return full(apply(m[phase == .pickup ? "Clamp" : "Segment"] ?? matrix_identity_float4x4, stage(p)))
        }
        func delta(_ time: Double) -> Point { center - source(time) }
        func angularError(_ time: Double) -> Float {
            guard let m = AssemblyMotion.demo?.matrices(at: time)[phase == .pickup ? "Clamp" : "Segment"] else {
                return 0
            }
            return angle - atan2(m.columns.1.z, m.columns.1.y) * 180 / .pi
        }
        func mm(_ p: Point) -> String {
            String(
                format: "X %+.0f   Y %+.0f   Z %+.0f", abs(p.x) < 0.0005 ? 0 : p.x * 1000,
                abs(p.y) < 0.0005 ? 0 : p.y * 1000, abs(p.z) < 0.0005 ? 0 : p.z * 1000)
        }
    }
}
nonisolated extension AssemblyAR.Features {
    typealias Point = AssemblyAR.Point
    func solve(_ phase: AssemblyAR.Phase) -> AssemblyAR.Solution? {
        if phase == .pickup {
            guard let panel = AssemblyMotion.demo?.matrices(at: AssemblyAR.feed)["Segment"] else { return nil }
            let p = bores.map { AssemblyAR.full(AssemblyAR.apply(panel, AssemblyAR.stage($0))) }
            return Self.fromBores(p)
        }
        return Self.fromSeams(seams)
    }
    // Four labelled inserts define the axes. The centre insert is recessed 255 mm in this asset.
    static func fromBores(_ p: [Point]) -> AssemblyAR.Solution? {
        guard p.count == 5, p.allSatisfy({ simd_length($0).isFinite }) else { return nil }
        let a = p[1] - p[0]
        let b = p[3] - p[2]
        let c = p[2] - p[0]
        guard abs(simd_length(a) - 0.96) < 0.005, simd_length(a - b) < 0.005,
            abs(simd_length(c) - 2.671302) < 0.005, abs(simd_dot(a, c)) < 0.005
        else { return nil }
        let x = simd_normalize(a + b)
        let z = simd_normalize(simd_cross(x, c))
        let y = simd_cross(z, x)
        let mid = (p[0] + p[3]) * 0.5
        guard simd_distance(mid - z * 0.345423, p[4]) < 0.005 else { return nil }
        return .init(phase: .pickup, center: p[4] + z * 0.255, x: x, y: y, z: z, landmarks: p)
    }
    // Use the adjacent segment's edge and the facing ring's axial datum, independently of the animation end.
    static func fromSeams(_ p: [Point]) -> AssemblyAR.Solution? {
        guard p.count == 6, p.allSatisfy({ simd_length($0).isFinite }) else { return nil }
        let edge = p[1] - p[0]
        let radial = p[0] - p[2]
        guard abs(simd_length(edge) - 1.326) < 0.005, abs(simd_length(radial) - 0.40) < 0.005,
            simd_distance(p[3] - p[2], edge) < 0.005, abs(simd_dot(edge, radial)) < 0.005
        else { return nil }
        let x = simd_normalize(edge)
        let y = simd_normalize(simd_cross(radial, x))
        let z = simd_cross(x, y)
        let correction = simd_dot(p[4] - p[1], x) - 0.024
        let datum = (p[0] + p[1]) * 0.5 + z * 2.50
        let seatAxis = datum + x * correction
        let seamAngle: Float = 0.40 * .pi / 180
        let mateNormal = z * cos(seamAngle) + y * sin(seamAngle)
        let mateAxis = seatAxis + x * 0.687
        guard abs(correction) < 0.005, simd_distance(mateAxis - p[4], mateNormal * 2.5) < 0.005,
            simd_distance(mateAxis - p[5], mateNormal * 2.9) < 0.005
        else { return nil }
        let turn: Float = 35.2 * .pi / 180
        let normal = z * cos(turn) + y * sin(turn)
        return .init(
            phase: .place, center: seatAxis - normal * 2.50, x: x, y: simd_cross(normal, x), z: normal,
            landmarks: p)
    }
}

nonisolated extension AssemblyAR.Solution {
    typealias Point = AssemblyAR.Point
    struct Line {
        let a, b: Point
        let radius: Float
        let warm: Bool
    }
    // Edge strips and a target reticle in the same 3-D reference frame as the panel.
    var lines: [Line] {
        var lines = [Line]()
        func line(_ a: Point, _ b: Point, _ width: Float = 0.00083, _ warm: Bool = false) {
            lines.append(.init(a: AssemblyAR.stage(a), b: AssemblyAR.stage(b), radius: width, warm: warm))
        }
        func arc(_ side: Float, _ deg: Float, _ r: Float) -> Point {
            let a = deg * .pi / 180
            return center + x * side + y * (sin(a) * r) + z * (2.5 - cos(a) * r)
        }
        let w: Float = 0.665
        for side in [-w, w] {
            for r: Float in [2.492, 2.909] {
                for i in 0..<16 {
                    let angle = Float(i) * 4.35 - 34.8
                    line(arc(side, angle, r), arc(side, angle + 4.35, r))
                }
            }
        }
        for a: Float in [-34.8, 34.8] {
            for r: Float in [2.492, 2.909] { line(arc(-w, a, r), arc(w, a, r)) }
            for side in [-w, w] { line(arc(side, a, 2.492), arc(side, a, 2.909)) }
        }
        let c = center + z * 0.035
        func circle(_ i: Int) -> Point {
            let a = Float(i) * .pi / 12
            return c + x * (0.185 * cos(a)) + y * (0.185 * sin(a))
        }
        for i in 0..<24 { line(circle(i), circle(i + 1), 0.0012, true) }
        for v in [x, y] { line(c - v * 0.29, c + v * 0.29, 0.001, true) }
        line(c, c + z * 0.38, 0.001, true)
        if phase == .place {
            for (i, j) in [(0, 1), (0, 2), (1, 3), (4, 5)] { line(landmarks[i], landmarks[j], 0.0011, true) }
        }
        return lines
    }
    var dots: [Point] {
        if phase == .pickup {
            let origin = center + z * 2.5
            return landmarks.prefix(4).map { AssemblyAR.stage(origin + simd_normalize($0 - origin) * 2.47) }
        }
        return landmarks.map(AssemblyAR.stage)
    }
}
