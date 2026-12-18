import Foundation
import simd

/// Local storyboard, independent of recorded requests, tracking and machine interfaces.
nonisolated struct AssemblyMotion: Decodable {
    struct Key: Decodable {
        let time: Double
        let reach, lift, angle, cart: Float
        let title, note: String
    }
    let grip, release: Double
    let keys: [Key]
    var stops: [Key] { keys.filter { !$0.title.isEmpty } }
    var duration: Double { keys.last?.time ?? 0 }

    static let groups = [
        "Fixed", "Turn", "Slide", "RodX", "Guide", "Carriage", "Clamp", "Lift", "RodLift", "Eye", "Stage",
        "Jacket", "Services", "Lining", "Segment", "Trolley", "WheelA", "WheelB", "Rail", "Bolts", "Socket",
    ]
    static let tintGroups = [
        "Slide": "Slide", "RodX": "Slide", "Carriage": "Slide", "Guide": "Slide", "Turn": "Turn", "Lift": "Lift",
        "RodLift": "Lift", "Eye": "Lift", "Clamp": "Clamp", "Segment": "Segment",
    ]
    static let demo: Self? = {
        guard let url = Bundle.main.url(forResource: "AssemblyMotion", withExtension: "json"),
            let data = try? Data(contentsOf: url), let plan = try? JSONDecoder().decode(Self.self, from: data),
            plan.keys.first?.time == 0, plan.stops.first?.time == 0, plan.stops.last?.time == plan.duration,
            0 < plan.grip, plan.grip < plan.release, plan.release < plan.duration,
            plan.keys.contains(where: { $0.time == plan.grip }),
            plan.keys.contains(where: { $0.time == plan.release }),
            zip(plan.keys, plan.keys.dropFirst()).allSatisfy({ $0.time < $1.time })
        else { return nil }
        return plan
    }()

    enum Owner: String {
        case cart = "运片小车"
        case clamp = "举重钳"
        case ring = "已装环"
    }
    func owner(at t: Double) -> Owner { t < grip ? .cart : (t < release ? .clamp : .ring) }
    private func interpolated(_ t: Double) -> Key {
        guard let i = keys.firstIndex(where: { $0.time >= t }) else { return keys[keys.count - 1] }
        if i == 0 || keys[i].time == t { return keys[i] }
        let a = keys[i - 1]
        let b = keys[i]
        let v = Float((t - a.time) / (b.time - a.time))
        let w = v * v * (3 - 2 * v)
        func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * w }
        return Key(
            time: t, reach: mix(a.reach, b.reach), lift: mix(a.lift, b.lift), angle: mix(a.angle, b.angle),
            cart: mix(a.cart, b.cart), title: "", note: "")
    }
    /// Blender's tunnel axis is X. In the Y-up asset its centre is 0.0275 m above the origin.
    /// Mesh vertices are at the first pose. Rebuild absolute transforms on every seek.
    func matrices(at time: Double) -> [String: simd_float4x4] {
        let k = interpolated(time)
        func move(_ x: Float, _ y: Float) -> simd_float4x4 {
            var m = matrix_identity_float4x4
            m.columns.3 = [x * 0.05, y * 0.05, 0, 1]
            return m
        }
        func roll(_ angle: Float) -> simd_float4x4 {
            simd_float4x4(simd_quatf(angle: angle * .pi / 180, axis: [1, 0, 0]))
        }
        func along(_ x: Float, _ length: Float, _ original: Float) -> simd_float4x4 {
            move(x, 0) * simd_float4x4(diagonal: [length / original, 1, 1, 1]) * move(-x, 0)
        }
        let r = roll(k.angle)
        let lift = r * move(0, k.lift)
        let dx = k.reach - 0.10
        let tool = lift * move(dx, 0)
        let dc = k.cart - 4.22
        func wheel(_ x: Float) -> simd_float4x4 {
            let spin = simd_float4x4(simd_quatf(angle: -dc / 0.11, axis: [0, 0, 1]))
            return move(x + dc, -2.05) * spin * move(-x, 2.05)
        }
        // Freeze the segment at the placement key even if the empty tool subsequently moves.
        let hold = interpolated(min(time, release))
        let panel = time < grip ? move(dc, 0) : roll(hold.angle) * move(0.57 + hold.reach - 4.22, hold.lift - 0.94)
        let piston = move(0, 0.60) * simd_float4x4(diagonal: [1, (0.15 + k.lift) / 0.15, 1, 1]) * move(0, -0.60)
        let transforms: [String: simd_float4x4] = [
            "Turn": r, "Lift": r, "Slide": lift, "Eye": lift, "Clamp": tool, "Carriage": tool,
            "Guide": lift * along(-3.08, 2.60 + dx, 2.60), "RodX": lift * along(-1.08, 0.35 + k.reach, 0.45),
            "RodLift": r * piston,
            "Trolley": move(dc, 0), "WheelA": wheel(3.76), "WheelB": wheel(4.68), "Segment": panel, "Bolts": panel,
        ]
        let origin = move(0, 0.55)
        let inverse = move(0, -0.55)
        return transforms.mapValues { origin * $0 * inverse }
    }
}
