#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import RealityKit
import simd
import Testing
import UniformTypeIdentifiers
@testable import VRIK
@testable import VRIKCore
import VRMCore
@testable import VRMRealityKit

/// Visual inspection harness for VRIK across diverse VR poses and scenarios.
/// Run with `VRIK_VISUAL_OUT=/path/to/dir swift test --filter VRIKVisualInspectionTests`
/// to dump rendered PNGs for visual inspection.
@Suite("VRIK Visual Inspection", .serialized)
struct VRIKVisualInspectionTests {
    private static let renderSize = CGSize(width: 512, height: 512)

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var seedSanURL: URL {
        repoRoot.appendingPathComponent("Example/Example/Resources/Seed-san.vrm")
    }

    private static var outputDir: URL? {
        guard let path = ProcessInfo.processInfo.environment["VRIK_VISUAL_OUT"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    struct Scenario {
        let name: String
        let cameraPos: SIMD3<Float>
        let cameraTarget: SIMD3<Float>
        let steps: Int
        let deltaTime: Float
        let makeTargets: (_ step: Int, _ headRest: SIMD3<Float>, _ chestY: Float) -> VRIKTargets
        let configure: ((inout VRIKConfiguration) -> Void)?

        init(
            name: String,
            cameraPos: SIMD3<Float> = SIMD3<Float>(0.55, 1.0, 2.35),
            cameraTarget: SIMD3<Float> = SIMD3<Float>(0, 0.88, 0),
            steps: Int = 30,
            deltaTime: Float = 1.0 / 60.0,
            configure: ((inout VRIKConfiguration) -> Void)? = nil,
            makeTargets: @escaping (_ step: Int, _ headRest: SIMD3<Float>, _ chestY: Float) -> VRIKTargets
        ) {
            self.name = name
            self.cameraPos = cameraPos
            self.cameraTarget = cameraTarget
            self.steps = steps
            self.deltaTime = deltaTime
            self.configure = configure
            self.makeTargets = makeTargets
        }
    }

    @Test("Render VRIK scenarios for visual inspection")
    @MainActor
    func renderAllVRIKScenarios() async throws {
        guard let outDir = Self.outputDir else {
            return
        }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let scenarios: [Scenario] = [
            // 1. Standing relaxed: hands hanging naturally near hips/thighs
            Scenario(
                name: "01_standing_relaxed",
                cameraPos: SIMD3<Float>(0.45, 0.95, 2.30),
                cameraTarget: SIMD3<Float>(0, 0.88, 0)
            ) { _, head, _ in
                VRIKTargets(
                    head: VRIKTarget(position: head, rotation: .identity),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.24, 0.80, 0.06)),
                    rightHand: VRIKTarget(position: SIMD3<Float>(-0.24, 0.80, 0.06))
                )
            },

            // 2. Hands forward at chest height (controller / UI interaction)
            Scenario(
                name: "02_hands_forward_chest",
                cameraPos: SIMD3<Float>(0.95, 1.05, 2.10),
                cameraTarget: SIMD3<Float>(0, 0.95, 0.1)
            ) { _, head, chestY in
                VRIKTargets(
                    head: VRIKTarget(position: head, rotation: VRIKQuaternion(eulerYXZ: 0, pitch: 0.15, roll: 0)),
                    leftHand: VRIKTarget(
                        position: SIMD3<Float>(0.16, chestY - 0.16, 0.34),
                        rotation: Self.makeHandRotation(
                            isLeft: true,
                            fingers: SIMD3<Float>(-0.2, 0.15, 0.95),
                            palm: SIMD3<Float>(-0.3, -0.9, 0.1)
                        )
                    ),
                    rightHand: VRIKTarget(
                        position: SIMD3<Float>(-0.16, chestY - 0.16, 0.34),
                        rotation: Self.makeHandRotation(
                            isLeft: false,
                            fingers: SIMD3<Float>(0.2, 0.15, 0.95),
                            palm: SIMD3<Float>(0.3, -0.9, 0.1)
                        )
                    )
                )
            },

            // 3. Overhead wave (right hand high, left hand relaxed)
            Scenario(
                name: "03_wave_overhead",
                cameraPos: SIMD3<Float>(0.35, 1.05, 2.45),
                cameraTarget: SIMD3<Float>(0, 0.95, 0)
            ) { _, head, _ in
                VRIKTargets(
                    head: VRIKTarget(position: head, rotation: VRIKQuaternion(eulerYXZ: -0.15, pitch: -0.05, roll: 0.08)),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.22, 0.84, 0.08)),
                    rightHand: VRIKTarget(
                        position: SIMD3<Float>(-0.34, head.y + 0.28, 0.14),
                        rotation: Self.makeHandRotation(
                            isLeft: false,
                            fingers: SIMD3<Float>(-0.35, 0.92, 0.10),
                            palm: SIMD3<Float>(0.10, -0.10, 0.98)
                        )
                    )
                )
            },

            // 4. Cross-body reach (left hand reaching across to right side)
            Scenario(
                name: "04_reach_cross_body",
                cameraPos: SIMD3<Float>(0.55, 1.05, 2.25),
                cameraTarget: SIMD3<Float>(0, 0.95, 0.05)
            ) { _, head, chestY in
                VRIKTargets(
                    head: VRIKTarget(position: head, rotation: VRIKQuaternion(eulerYXZ: -0.25, pitch: 0.1, roll: 0)),
                    leftHand: VRIKTarget(position: SIMD3<Float>(-0.18, chestY - 0.06, 0.32)),
                    rightHand: VRIKTarget(position: SIMD3<Float>(-0.28, 0.85, 0.08))
                )
            },

            // 5. Crouch / squat (head lowered by 0.42m, side-3/4 view)
            Scenario(
                name: "05_crouch_squat",
                cameraPos: SIMD3<Float>(1.45, 0.78, 1.85),
                cameraTarget: SIMD3<Float>(0, 0.62, 0)
            ) { _, head, _ in
                let crouchedHead = SIMD3<Float>(head.x, head.y - 0.42, head.z + 0.06)
                return VRIKTargets(
                    head: VRIKTarget(position: crouchedHead, rotation: VRIKQuaternion(eulerYXZ: 0, pitch: 0.25, roll: 0)),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.22, crouchedHead.y - 0.36, 0.30)),
                    rightHand: VRIKTarget(position: SIMD3<Float>(-0.22, crouchedHead.y - 0.36, 0.30))
                )
            },

            // 6. Large head turn (75 deg yaw) to test deadzone + body yaw follow + spine distribution
            Scenario(
                name: "06_head_turn_large",
                cameraPos: SIMD3<Float>(0.55, 1.0, 2.35),
                cameraTarget: SIMD3<Float>(0, 0.90, 0),
                steps: 60
            ) { _, head, chestY in
                let yaw: Float = 1.30 // ~75 deg
                let rot = VRIKQuaternion(eulerYXZ: yaw, pitch: -0.10, roll: 0)
                return VRIKTargets(
                    head: VRIKTarget(position: head, rotation: rot),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.26, chestY - 0.28, 0.16)),
                    rightHand: VRIKTarget(position: SIMD3<Float>(-0.18, chestY - 0.22, 0.28))
                )
            },

            // 7. Lean forward & look down (inspecting table/object)
            Scenario(
                name: "07_lean_forward",
                cameraPos: SIMD3<Float>(1.65, 0.95, 1.65),
                cameraTarget: SIMD3<Float>(0, 0.85, 0.12)
            ) { _, head, _ in
                let leanedHead = SIMD3<Float>(head.x, head.y - 0.16, head.z + 0.24)
                return VRIKTargets(
                    head: VRIKTarget(position: leanedHead, rotation: VRIKQuaternion(eulerYXZ: 0, pitch: 0.65, roll: 0)),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.20, leanedHead.y - 0.40, leanedHead.z + 0.16)),
                    rightHand: VRIKTarget(position: SIMD3<Float>(-0.20, leanedHead.y - 0.40, leanedHead.z + 0.16))
                )
            },

            // 8. Procedural locomotion mid-step (walking laterally)
            Scenario(
                name: "08_locomotion_midstep",
                cameraPos: SIMD3<Float>(0.20, 0.92, 2.45),
                cameraTarget: SIMD3<Float>(0.20, 0.85, 0),
                steps: 28
            ) { step, head, _ in
                let t = Float(step) / 27.0
                let dx = t * 0.42
                return VRIKTargets(
                    head: VRIKTarget(position: SIMD3<Float>(head.x + dx, head.y, head.z), rotation: .identity),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.24 + dx, 0.85, 0.10)),
                    rightHand: VRIKTarget(position: SIMD3<Float>(-0.24 + dx, 0.85, 0.10))
                )
            },

            // 9. One-hand selfie (right hand holding smartphone in front & slightly up/right, head tilted)
            Scenario(
                name: "09_selfie_one_hand_front",
                cameraPos: SIMD3<Float>(-0.55, 1.32, 1.45),
                cameraTarget: SIMD3<Float>(-0.08, 1.24, 0.10)
            ) { _, head, chestY in
                VRIKTargets(
                    head: VRIKTarget(
                        position: head,
                        rotation: VRIKQuaternion(eulerYXZ: -0.18, pitch: -0.05, roll: 0.12)
                    ),
                    leftHand: VRIKTarget(
                        position: SIMD3<Float>(0.18, chestY - 0.10, 0.22),
                        rotation: Self.makeHandRotation(
                            isLeft: true,
                            fingers: SIMD3<Float>(-0.3, 0.85, 0.4),
                            palm: SIMD3<Float>(0.2, -0.3, 0.9)
                        )
                    ),
                    rightHand: VRIKTarget(
                        position: SIMD3<Float>(-0.26, head.y + 0.04, 0.42),
                        rotation: Self.makeHandRotation(
                            isLeft: false,
                            fingers: SIMD3<Float>(0.25, 0.75, 0.60),
                            palm: SIMD3<Float>(0.35, 0.20, -0.90)
                        )
                    )
                )
            },

            // 10. One-hand selfie from side/3-4 angle to inspect elbow, shoulder, and wrist twist
            Scenario(
                name: "10_selfie_one_hand_side",
                cameraPos: SIMD3<Float>(-1.35, 1.32, 0.75),
                cameraTarget: SIMD3<Float>(-0.10, 1.24, 0.15)
            ) { _, head, chestY in
                VRIKTargets(
                    head: VRIKTarget(
                        position: head,
                        rotation: VRIKQuaternion(eulerYXZ: -0.18, pitch: -0.05, roll: 0.12)
                    ),
                    leftHand: VRIKTarget(
                        position: SIMD3<Float>(0.18, chestY - 0.10, 0.22),
                        rotation: Self.makeHandRotation(
                            isLeft: true,
                            fingers: SIMD3<Float>(-0.3, 0.85, 0.4),
                            palm: SIMD3<Float>(0.2, -0.3, 0.9)
                        )
                    ),
                    rightHand: VRIKTarget(
                        position: SIMD3<Float>(-0.26, head.y + 0.04, 0.42),
                        rotation: Self.makeHandRotation(
                            isLeft: false,
                            fingers: SIMD3<Float>(0.25, 0.75, 0.60),
                            palm: SIMD3<Float>(0.35, 0.20, -0.90)
                        )
                    )
                )
            },

            // 11. High-angle selfie (arm extended up and forward, looking up at phone)
            Scenario(
                name: "11_selfie_high_angle",
                cameraPos: SIMD3<Float>(-0.65, 1.48, 1.55),
                cameraTarget: SIMD3<Float>(-0.08, 1.30, 0.10)
            ) { _, head, _ in
                VRIKTargets(
                    head: VRIKTarget(
                        position: head,
                        rotation: VRIKQuaternion(eulerYXZ: -0.22, pitch: -0.28, roll: 0.10)
                    ),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.22, 0.85, 0.08)),
                    rightHand: VRIKTarget(
                        position: SIMD3<Float>(-0.30, head.y + 0.22, 0.46),
                        rotation: Self.makeHandRotation(
                            isLeft: false,
                            fingers: SIMD3<Float>(0.15, 0.85, 0.50),
                            palm: SIMD3<Float>(0.30, -0.25, -0.92)
                        )
                    )
                )
            },

            // 12. Two-hand smartphone hold (looking at phone / two-hand selfie)
            Scenario(
                name: "12_phone_two_hands",
                cameraPos: SIMD3<Float>(0.65, 1.22, 1.50),
                cameraTarget: SIMD3<Float>(0.0, 1.15, 0.18)
            ) { _, head, chestY in
                VRIKTargets(
                    head: VRIKTarget(
                        position: head,
                        rotation: VRIKQuaternion(eulerYXZ: 0, pitch: 0.32, roll: 0)
                    ),
                    leftHand: VRIKTarget(
                        position: SIMD3<Float>(0.07, chestY - 0.12, 0.34),
                        rotation: Self.makeHandRotation(
                            isLeft: true,
                            fingers: SIMD3<Float>(-0.25, 0.35, 0.90),
                            palm: SIMD3<Float>(-0.85, 0.35, -0.35)
                        )
                    ),
                    rightHand: VRIKTarget(
                        position: SIMD3<Float>(-0.07, chestY - 0.12, 0.34),
                        rotation: Self.makeHandRotation(
                            isLeft: false,
                            fingers: SIMD3<Float>(0.25, 0.35, 0.90),
                            palm: SIMD3<Float>(0.85, 0.35, -0.35)
                        )
                    )
                )
            },
        ]

        let renderer = OffscreenRenderer.shared

        for scenario in scenarios {
            let image = try await renderScenario(scenario, renderer: renderer)
            let url = outDir.appendingPathComponent("\(scenario.name).png")
            try writePNG(image, to: url)
        }
    }

    @MainActor
    private func renderScenario(_ scenario: Scenario, renderer: OffscreenRenderer) async throws -> CGImage {
        renderer.camera.position = scenario.cameraPos
        renderer.camera.look(at: scenario.cameraTarget, from: scenario.cameraPos, relativeTo: nil)

        let stage = Entity()
        renderer.anchor.addChild(stage)
        defer { stage.removeFromParent() }

        // Floor reference grid / plane at y = 0
        var floorMat = SimpleMaterial()
        floorMat.color = .init(tint: NSColor(red: 0.35, green: 0.37, blue: 0.40, alpha: 1.0))
        floorMat.roughness = 0.9
        let floor = ModelEntity(
            mesh: .generatePlane(width: 4.0, depth: 4.0),
            materials: [floorMat]
        )
        floor.position = SIMD3<Float>(0, 0, 0)
        stage.addChild(floor)

        var vrmConfig = VRMConfiguration.default
        vrmConfig.materialMode = .automatic
        vrmConfig.updateMode = .manual
        let avatar = try await Entity.loadVRM(contentsOf: Self.seedSanURL, configuration: vrmConfig)
        avatar.vrmHumanoidPose?.readsExternalBoneTransforms = true
        avatar.vrmHumanoidPose?.externalBoneReadScope = .humanoidOnly
        stage.addChild(avatar)

        guard let document = avatar.vrm?.document else {
            throw NSError(domain: "VRIKVisualInspectionTests", code: 2)
        }

        // Compute rest head/chest positions from VRMNodeGraph
        var graph = VRMNodeGraph(document: document)
        graph.updateWorldTransforms()
        let headRest: SIMD3<Float>
        if let idx = document.humanoid.nodeIndex(for: .head), idx < graph.nodeCount {
            headRest = graph.modelMatrices[idx].transformPoint(.zero)
        } else {
            headRest = SIMD3<Float>(0, 1.45, 0)
        }
        let chestY: Float
        if let idx = document.humanoid.nodeIndex(for: .leftUpperArm), idx < graph.nodeCount {
            chestY = graph.modelMatrices[idx].transformPoint(.zero).y
        } else {
            chestY = headRest.y * 0.85
        }

        let mapping = makeVRIKMapping(for: document)
        var ikConfig = VRIKConfiguration()
        scenario.configure?(&ikConfig)

        var vrikComp = VRIKComponent(
            mapping: mapping,
            targets: scenario.makeTargets(0, headRest, chestY),
            configuration: ikConfig,
            floorY: 0,
            isEnabled: true
        )

        // Drive VRIK + VRM deterministically for `scenario.steps` frames
        let runtimeState = VRIKRuntimeState(ownerEntity: avatar, component: vrikComp)
        var lastTargets = vrikComp.targets
        for step in 0..<scenario.steps {
            let targets = scenario.makeTargets(step, headRest, chestY)
            vrikComp.targets = targets
            lastTargets = targets
            runtimeState.update(entity: avatar, component: vrikComp, deltaTime: scenario.deltaTime)
            avatar.updateVRM(deltaTime: scenario.deltaTime)
        }

        // Add subtle target markers or smartphone prop for selfie scenarios
        if scenario.name.contains("selfie") || scenario.name.contains("phone") {
            let phonePos: SIMD3<Float>
            let phoneRot: simd_quatf
            if scenario.name == "12_phone_two_hands",
               let lh = lastTargets.leftHand, let rh = lastTargets.rightHand {
                phonePos = (lh.resolvedPosition + rh.resolvedPosition) * 0.5 + SIMD3<Float>(0, 0.04, 0.02)
                phoneRot = simd_quatf(angle: -0.35, axis: SIMD3<Float>(1, 0, 0))
            } else if let rh = lastTargets.rightHand {
                phonePos = rh.resolvedPosition + SIMD3<Float>(0.0, 0.05, 0.01)
                phoneRot = (rh.resolvedRotation ?? .identity).simdQuat
            } else {
                phonePos = .zero
                phoneRot = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            }
            var bodyMat = SimpleMaterial()
            bodyMat.color = .init(tint: .black)
            bodyMat.roughness = 0.25
            let phone = ModelEntity(
                mesh: .generateBox(width: 0.075, height: 0.155, depth: 0.009, cornerRadius: 0.004),
                materials: [bodyMat]
            )
            phone.position = phonePos
            phone.orientation = phoneRot
            stage.addChild(phone)
        } else {
            if let lh = lastTargets.leftHand {
                let marker = ModelEntity(
                    mesh: .generateSphere(radius: 0.022),
                    materials: [UnlitMaterial(color: .systemBlue)]
                )
                marker.position = lh.resolvedPosition
                stage.addChild(marker)
            }
            if let rh = lastTargets.rightHand {
                let marker = ModelEntity(
                    mesh: .generateSphere(radius: 0.022),
                    materials: [UnlitMaterial(color: .systemRed)]
                )
                marker.position = rh.resolvedPosition
                stage.addChild(marker)
            }
        }

        try await Task.sleep(for: .milliseconds(120))

        let nsImage: NSImage = await withCheckedContinuation { cont in
            renderer.arView.snapshot(saveToHDR: false) { img in
                cont.resume(returning: img ?? NSImage())
            }
        }
        var rect = CGRect(origin: .zero, size: Self.renderSize)
        guard let cgImage = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw NSError(domain: "VRIKVisualInspectionTests", code: 1)
        }
        return cgImage
    }

    /// Builds a T-pose-relative hand rotation from desired finger direction and palm normal in model space.
    /// VRM 1.0 T-pose: left fingers = +X, right fingers = -X, palm = -Y, thumb = +Z.
    private static func makeHandRotation(
        isLeft: Bool,
        fingers: SIMD3<Float>,
        palm: SIMD3<Float>
    ) -> VRIKQuaternion {
        let f = simd_normalize(fingers)
        let p = simd_normalize(palm - f * simd_dot(palm, f))
        // T-pose basis: X = +X (left fingers) or -X (right fingers), Y = -palm (back of hand = +Y), Z = cross(X, Y)
        let xAxis = isLeft ? f : -f
        let yAxis = -p
        let zAxis = simd_normalize(simd_cross(xAxis, yAxis))
        let yOrtho = simd_normalize(simd_cross(zAxis, xAxis))
        let mat = simd_float3x3(columns: (xAxis, yOrtho, zAxis))
        return VRIKQuaternion(simd_quatf(mat)).normalized
    }

    private func makeVRIKMapping(for document: VRMDocument) -> VRIKRigMapping {
        var map: [VRIKJoint: String] = [:]
        let pairs: [(VRIKJoint, VRMHumanoidBone)] = [
            (.hips, .hips),
            (.spine, .spine),
            (.chest, .chest),
            (.upperChest, .upperChest),
            (.neck, .neck),
            (.head, .head),
            (.leftShoulder, .leftShoulder),
            (.leftUpperArm, .leftUpperArm),
            (.leftLowerArm, .leftLowerArm),
            (.leftHand, .leftHand),
            (.rightShoulder, .rightShoulder),
            (.rightUpperArm, .rightUpperArm),
            (.rightLowerArm, .rightLowerArm),
            (.rightHand, .rightHand),
            (.leftUpperLeg, .leftUpperLeg),
            (.leftLowerLeg, .leftLowerLeg),
            (.leftFoot, .leftFoot),
            (.rightUpperLeg, .rightUpperLeg),
            (.rightLowerLeg, .rightLowerLeg),
            (.rightFoot, .rightFoot),
        ]
        for (joint, bone) in pairs {
            if let idx = document.humanoid.nodeIndex(for: bone),
               idx < document.gltf.nodes.count,
               let name = document.gltf.nodes[idx].name {
                map[joint] = name
            }
        }
        return map.isEmpty ? .autoDetect : .custom(map)
    }

    @MainActor
    private final class OffscreenRenderer {
        static let shared = OffscreenRenderer()

        let window: NSWindow
        let arView: ARView
        let anchor: AnchorEntity
        let camera: PerspectiveCamera
        let light: DirectionalLight

        private init() {
            let frame = CGRect(origin: .zero, size: VRIKVisualInspectionTests.renderSize)
            arView = ARView(frame: frame)
            arView.environment.background = .color(NSColor(red: 0.22, green: 0.23, blue: 0.26, alpha: 1.0))

            window = NSWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = arView
            window.orderBack(nil)

            anchor = AnchorEntity(world: .zero)
            arView.scene.addAnchor(anchor)

            camera = PerspectiveCamera()
            anchor.addChild(camera)

            light = DirectionalLight()
            light.light.intensity = 2400
            light.look(at: .zero, from: SIMD3<Float>(1.0, 1.8, 1.6), relativeTo: nil)
            anchor.addChild(light)
        }
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "VRIKVisualInspectionTests", code: 3)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "VRIKVisualInspectionTests", code: 4)
        }
    }
}
#endif
