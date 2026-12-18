import RealityKit
import SwiftUI
import UIKit

@MainActor final class ReviewStageDirector {
    private var parts = [String: Entity]()
    private var originals = [String: [(ModelEntity, ModelComponent)]]()
    private var active: String?
    private var appliedTime: Double?
    private var ghost: Entity?
    private var activePhase: AssemblyAR.Phase?
    private let locator = Entity()
    private let vector = Entity()
    private func ink(_ warm: Bool, _ opacity: Float = 1) -> UnlitMaterial {
        var m = UnlitMaterial(
            color: warm
                ? UIColor(red: 1, green: 0.7, blue: 0.12, alpha: 1)
                : UIColor(red: 0.06, green: 0.97, blue: 0.92, alpha: 1))
        m.blending = .transparent(opacity: .init(floatLiteral: opacity))
        m.writesDepth = false
        m.readsDepth = false
        return m
    }
    private func stroke(_ n: Entity, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r: Float) {
        let d = b - a
        let length = simd_length(d)
        n.isEnabled = length > 0.0001
        guard n.isEnabled else { return }
        n.position = (a + b) / 2
        n.orientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: d / length)
        n.scale = [r, length, r]
    }
    private func project(_ pose: AssemblyPose, _ model: Entity) {
        if activePhase != pose.ar || ghost?.parent !== model {
            ghost?.removeFromParent()
            ghost = nil
            activePhase = pose.ar
        }
        guard let p = pose.ar, let s = AssemblyAR.Features.model?.solve(p) else { return }
        if ghost == nil, let piece = parts["Segment"] {
            let overlay = Entity()
            overlay.name = "ARPreview"
            model.addChild(overlay)
            ghost = overlay
            let copy = piece.clone(recursive: true)
            copy.name = "PreviewSurface"
            let fill = ink(false, 0.30)
            func shade(_ node: Entity) {
                if var mesh = node.components[ModelComponent.self] {
                    mesh.materials = mesh.materials.map { _ in fill }
                    node.components.set(mesh)
                }
                for child in node.children { shade(child) }
            }
            shade(copy)
            copy.transform = Transform(matrix: s.transform)
            overlay.addChild(copy)
            let rod = MeshResource.generateCylinder(height: 1, radius: 1)
            let teal = ink(false)
            let amber = ink(true)
            for line in s.lines {
                let n = ModelEntity(mesh: rod, materials: [line.warm ? amber : teal])
                stroke(n, line.a, line.b, line.radius)
                overlay.addChild(n)
            }
            let dot = MeshResource.generateSphere(radius: 0.0031)
            for point in s.dots {
                let n = ModelEntity(mesh: dot, materials: [amber])
                n.position = point
                overlay.addChild(n)
            }
            locator.components.set(ModelComponent(mesh: dot, materials: [amber]))
            vector.components.set(ModelComponent(mesh: rod, materials: [ink(true, 0.75)]))
            overlay.addChild(locator)
            overlay.addChild(vector)
        }
        let a = AssemblyAR.stage(s.source(pose.time))
        let b = AssemblyAR.stage(s.center)
        locator.position = a
        stroke(vector, a, b, 0.00072)
    }
    func prepare(_ model: Entity) throws {
        for id in AssemblyMotion.groups {
            guard let n = model.findEntity(named: id) else { throw CocoaError(.fileReadCorruptFile) }
            parts[id] = n
            guard AssemblyMotion.tintGroups[id] != nil else { continue }
            func visit(_ node: Entity) {
                if let mesh = node as? ModelEntity, let component = mesh.model {
                    originals[id, default: []].append((mesh, component))
                }
                for child in node.children { visit(child) }
            }
            visit(n)
            guard originals[id]?.isEmpty == false else { throw CocoaError(.fileReadCorruptFile) }
        }
        let hit = ShapeResource.generateBox(size: [0.6, 0.29, 0.42])
        model.components.set(CollisionComponent(shapes: [hit]))
        model.components.set(InputTargetComponent())
    }
    func apply(_ pose: AssemblyPose, to model: Entity, space: BoundingBox) {
        let ext = space.extents
        let pitch = simd_quatf(angle: pose.pitch, axis: [1, 0, 0])
        model.orientation = pitch * simd_quatf(angle: pose.yaw, axis: [0, 1, 0])
        // The view origin is at the depth midpoint, while the converted layout can start at z=0.
        let scale =
            min(ext.x / 0.90, ext.y / (0.84 + 0.12 * abs(sin(pose.pitch))), ext.z / 0.91) * Float(pose.zoom)
        model.scale = SIMD3(repeating: scale)
        let origin = SIMD3<Float>(space.center.x, space.center.y + 0.047 * scale, 0)
        model.position = origin - model.orientation.act(pose.focus) * scale
        if let plan = AssemblyMotion.demo, appliedTime != pose.time {
            for (id, matrix) in plan.matrices(at: pose.time) { parts[id]?.transform = Transform(matrix: matrix) }
            parts["Bolts"]?.isEnabled = pose.time >= plan.release
            appliedTime = pose.time
        }
        for id in AssemblyPose.context { parts[id]?.isEnabled = pose.visible(id) }
        project(pose, model)
        if active != pose.highlight {
            for (id, meshes) in originals {
                for (mesh, original) in meshes {
                    var component = original
                    if AssemblyMotion.tintGroups[id] == pose.highlight {
                        // Preserve the imported paint, wear and roughness maps when a part is selected.
                        component.materials = original.materials.map { source -> any RealityKit.Material in
                            guard var surface = source as? PhysicallyBasedMaterial else { return source }
                            surface.emissiveColor = .init(
                                color: UIColor(red: 1, green: 0.66, blue: 0.18, alpha: 1))
                            surface.emissiveIntensity = 0.08
                            return surface
                        }
                    }
                    mesh.model = component
                }
            }
            active = pose.highlight
        }
    }
}
struct AssemblyStage: View {
    let pose: AssemblyPose
    @State private var stage = ReviewStageDirector()
    @State private var failed = false
    var body: some View {
        GeometryReader3D { proxy in
            RealityView { content in
                do {
                    guard let url = Bundle.main.url(forResource: "Assembly", withExtension: "usdz") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    let model = try await Entity(contentsOf: url)
                    try Task.checkCancellation()
                    try stage.prepare(model)
                    content.add(model)
                    stage.apply(
                        pose, to: model, space: content.convert(proxy.frame(in: .local), from: .local, to: .scene))
                } catch is CancellationError {} catch { failed = true }
            } update: { content in
                if let model = content.entities.first {
                    stage.apply(
                        pose, to: model, space: content.convert(proxy.frame(in: .local), from: .local, to: .scene))
                }
            }
            .overlay { if failed { Text("沙盘加载失败，请检查 Assembly.usdz。") } }
        }.frame(maxDepth: .infinity)
    }
}
