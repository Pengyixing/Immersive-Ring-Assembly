import AppKit
import SceneKit
import SwiftUI

struct AssemblyStage: NSViewRepresentable {
    let pose: AssemblyPose
    @MainActor final class Director {
        let root = SCNNode()
        let camera = SCNNode()
        private var parts = [String: SCNNode]()
        private var materials = [String: [SCNMaterial]]()
        private var active: String?
        private var appliedTime: Double?
        private var zoom = 1.0
        private var ghost: SCNNode?
        private var activePhase: AssemblyAR.Phase?
        private let locator = SCNNode()
        private let vector = SCNNode()
        private func ink(_ warm: Bool, _ alpha: CGFloat = 1) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents =
                warm
                ? NSColor(srgbRed: 1, green: 0.70, blue: 0.12, alpha: 1)
                : NSColor(srgbRed: 0.08, green: 0.95, blue: 0.93, alpha: 1)
            m.transparency = alpha
            m.isDoubleSided = false
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = false
            return m
        }
        private func stroke(_ n: SCNNode, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r: Float) {
            let d = b - a
            let length = simd_length(d)
            n.isHidden = length < 0.0001
            if n.isHidden { return }
            n.simdPosition = (a + b) / 2
            n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: d / length)
            n.simdScale = [r, length, r]
        }
        private func project(_ pose: AssemblyPose) {
            if pose.ar != activePhase {
                ghost?.removeFromParentNode()
                ghost = nil
                activePhase = pose.ar
            }
            guard let p = pose.ar, let s = AssemblyAR.Features.model?.solve(p) else { return }
            if ghost == nil, let piece = parts["Segment"] {
                let overlay = SCNNode()
                overlay.name = "ARPreview"
                root.addChildNode(overlay)
                ghost = overlay
                let copy = piece.clone()
                copy.name = "PreviewSurface"
                let fill = ink(false, p == .pickup ? 0.36 : 0.29)
                copy.enumerateChildNodes { n, _ in
                    if let g = n.geometry?.copy() as? SCNGeometry {
                        n.geometry = g
                        g.materials = [fill]
                        n.renderingOrder = 201
                    }
                }
                copy.simdTransform = s.transform
                overlay.addChildNode(copy)
                let teal = ink(false)
                let amber = ink(true)
                func rod(_ m: SCNMaterial) -> SCNGeometry {
                    let g = SCNCylinder(radius: 1, height: 1)
                    g.radialSegmentCount = 8
                    g.materials = [m]
                    return g
                }
                let edge = rod(teal)
                let accent = rod(amber)
                for line in s.lines {
                    let n = SCNNode(geometry: line.warm ? accent : edge)
                    n.renderingOrder = line.warm ? 206 : 203
                    stroke(n, line.a, line.b, line.radius)
                    overlay.addChildNode(n)
                }
                let dot = SCNSphere(radius: 0.0031)
                dot.materials = [amber]
                for point in s.dots {
                    let n = SCNNode(geometry: dot)
                    n.simdPosition = point
                    n.renderingOrder = 207
                    overlay.addChildNode(n)
                }
                locator.geometry = dot
                locator.renderingOrder = 205
                overlay.addChildNode(locator)
                vector.geometry = rod(ink(true, 0.72))
                vector.renderingOrder = 204
                overlay.addChildNode(vector)
            }
            let a = AssemblyAR.stage(s.source(pose.time))
            let b = AssemblyAR.stage(s.center)
            locator.simdPosition = a
            stroke(vector, a, b, 0.00072)
        }
        func load(_ view: SCNView) throws {
            guard let url = Bundle.main.url(forResource: "Assembly", withExtension: "usdz") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let asset = try SCNScene(url: url)
            let scene = SCNScene()
            for node in asset.rootNode.childNodes { root.addChildNode(node) }
            for id in AssemblyMotion.groups {
                guard let n = root.childNode(withName: id, recursively: true) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                parts[id] = n
                n.enumerateChildNodes { node, _ in
                    if let g = node.geometry {
                        // Isolate materials shared by several components before highlighting one group.
                        g.materials = g.materials.map { ($0.copy() as? SCNMaterial) ?? $0 }
                        self.materials[id, default: []] += g.materials
                    }
                }
            }
            scene.rootNode.addChildNode(root)
            let lens = SCNCamera()
            lens.usesOrthographicProjection = true
            lens.zNear = 0.01
            lens.zFar = 10
            lens.wantsHDR = true
            lens.screenSpaceAmbientOcclusionIntensity = 1.2
            lens.screenSpaceAmbientOcclusionRadius = 0.014
            lens.screenSpaceAmbientOcclusionBias = 0.0007
            lens.wantsExposureAdaptation = false
            lens.automaticallyAdjustsZRange = false
            camera.camera = lens
            camera.position = SCNVector3(0, -0.021, 1)
            scene.rootNode.addChildNode(camera)
            func light(_ type: SCNLight.LightType, _ power: CGFloat, _ position: SCNVector3, _ tint: NSColor) {
                let node = SCNNode()
                let lamp = SCNLight()
                lamp.type = type
                lamp.intensity = power
                lamp.color = tint
                node.light = lamp
                node.position = position
                node.look(at: SCNVector3Zero)
                scene.rootNode.addChildNode(node)
            }
            light(.ambient, 315, SCNVector3(0, 1, 0.1), .white)
            light(.directional, 1010, SCNVector3(1, 2, 1.3), .white)
            light(.directional, 555, SCNVector3(-1, 0.7, -1), NSColor(red: 0.94, green: 0.96, blue: 1, alpha: 1))
            light(.directional, 335, SCNVector3(-1, 0, 1.4), .white)
            view.backgroundColor = .clear
            view.antialiasingMode = .multisampling4X
            view.scene = scene
            view.pointOfView = camera
        }
        func apply(_ p: AssemblyPose) {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            root.simdOrientation =
                simd_quatf(angle: p.pitch, axis: [1, 0, 0]) * simd_quatf(angle: p.yaw, axis: [0, 1, 0])
            root.simdPosition = -root.simdOrientation.act(p.focus)
            if let plan = AssemblyMotion.demo, appliedTime != p.time {
                for (id, matrix) in plan.matrices(at: p.time) { parts[id]?.simdTransform = matrix }
                parts["Bolts"]?.isHidden = p.time < plan.release
                appliedTime = p.time
            }
            zoom = p.zoom
            camera.camera?.orthographicScale =
                (0.285 + 0.080 * Double(abs(sin(p.pitch)) * abs(sin(p.pitch)))) / zoom
            for id in AssemblyPose.context { parts[id]?.isHidden = !p.visible(id) }
            if p.highlight != active {
                for (id, group) in AssemblyMotion.tintGroups {
                    for m in materials[id, default: []] {
                        m.emission.contents =
                            group == p.highlight
                            ? NSColor(red: 0.34, green: 0.205, blue: 0.03, alpha: 1) : NSColor.black
                    }
                }
                active = p.highlight
            }
            project(p)
            SCNTransaction.commit()
        }
    }
    func makeCoordinator() -> Director { Director() }
    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        do {
            try context.coordinator.load(view)
            context.coordinator.apply(pose)
        } catch {
            let errorLabel = NSTextField(labelWithString: "沙盘加载失败，请检查 Assembly.usdz 资源。")
            view.addSubview(errorLabel)
            errorLabel.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                errorLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        }
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SCNView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 640, height: proposal.height ?? 405)
    }
    func updateNSView(_ view: SCNView, context: Context) { context.coordinator.apply(pose) }
}
