import Foundation
import Observation
import RealityKit
import simd
import SwiftUI
import VRIK
import VRIKCore
import VRMCore
import VRMRealityKit

enum BundledSample: String, CaseIterable, Identifiable {
    case seedSan = "Seed-san"
    case constraintTwist = "VRM1_Constraint_Twist_Sample"
    case uvAnimationTest = "VRMC_materials_mtoon_UV_Animation_Test"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .seedSan: "Seed-san (VRM 1.0)"
        case .constraintTwist: "Twist Constraint Sample"
        case .uvAnimationTest: "MToon UV Animation Test"
        }
    }

    var subtitle: String {
        switch self {
        case .seedSan: "PBR + MToon, SpringBone, Expr LookAt"
        case .constraintTwist: "Roll/Aim Constraints, Bone LookAt"
        case .uvAnimationTest: "MToon UV Scroll/Rotation Mask"
        }
    }
}

enum CameraPreset: String, CaseIterable, Identifiable {
    case fullBody = "Body"
    case face = "Face"
    case side = "Side"
    case back = "Back"

    var id: String { rawValue }
}

enum DemoPose: String, CaseIterable, Identifiable {
    case relaxed = "Relaxed"
    case tPose = "T-Pose"
    case wave = "Wave"
    case twist = "Twist"

    var id: String { rawValue }
}

@MainActor
@Observable
final class VRMViewerViewModel {
    // MARK: - Scene Entities

    let sceneRoot: Entity
    let cameraEntity: PerspectiveCamera
    private let avatarAnchor: Entity
    private let keyLight = DirectionalLight()
    private let fillLight = DirectionalLight()
    private let lightGizmoEntity: ModelEntity = {
        let mesh = MeshResource.generateSphere(radius: 0.055)
        let mat = UnlitMaterial(color: .yellow)
        let entity = ModelEntity(mesh: mesh, materials: [mat])
        entity.name = "KeyLightGizmo"
        entity.isEnabled = false
        return entity
    }()

    private let ikHeadGizmo: ModelEntity = VRMViewerViewModel.makeIKGizmo(name: "VRIKHeadGizmo", color: .systemGreen)
    private let ikLeftHandGizmo: ModelEntity = VRMViewerViewModel.makeIKGizmo(name: "VRIKLeftHandGizmo", color: .systemBlue)
    private let ikRightHandGizmo: ModelEntity = VRMViewerViewModel.makeIKGizmo(name: "VRIKRightHandGizmo", color: .systemRed)

    // MARK: - Loaded Avatar State

    private(set) var avatar: Entity?
    private(set) var validationReport: VRMValidationReport?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var currentSourceName = "Seed-san.vrm"
    var selectedSample: BundledSample? = .seedSan
    private var currentData: Data?

    var vrm: VRMComponent? { avatar?.vrm }

    // MARK: - Orbit Camera State

    var cameraYaw: Float = 0.0
    var cameraPitch: Float = 0.08
    var cameraDistance: Float = 2.4
    var cameraTargetY: Float = 1.0

    // MARK: - Quick Live Verification Modes

    var isAutoIdleEnabled = false {
        didSet {
            if isAutoIdleEnabled && isVRIKEnabled {
                isVRIKEnabled = false
            }
            if !isAutoIdleEnabled && !isVRIKEnabled {
                applyDemoPose()
            }
        }
    }
    var isAutoBlinkEnabled = true {
        didSet {
            if !isAutoBlinkEnabled {
                avatar?.vrmExpressions?[.blink] = expressionWeights[.blink] ?? 0
            }
        }
    }
    var isWindGustEnabled = false {
        didSet {
            if !isWindGustEnabled {
                applySpringBone()
            }
        }
    }
    var isAutoOrbitLightEnabled = false {
        didSet {
            if !isAutoOrbitLightEnabled {
                applyLighting()
            }
        }
    }

    // MARK: - VRIK Demo (VRM 1.0 right-handed: +Y up, +Z forward, +X avatar left, -X avatar right)

    private var ikCalibratedHeadPos = SIMD3<Float>(0.0, 1.35, 0.0)
    private var ikCalibratedLeftHandPos = SIMD3<Float>(0.24, 1.05, 0.24)
    private var ikCalibratedRightHandPos = SIMD3<Float>(-0.24, 1.15, 0.26)

    var isVRIKEnabled = false {
        didSet {
            if isVRIKEnabled {
                isAutoIdleEnabled = false
            }
            applyVRIKState()
        }
    }
    var isVRIKAutoDemoEnabled = true {
        didSet {
            if !isVRIKAutoDemoEnabled {
                syncVRIKTargets()
            }
        }
    }
    var isVRIKLocomotionEnabled = true {
        didSet { syncVRIKTargets() }
    }
    var showsVRIKTargetGizmos = true {
        didSet { updateVRIKGizmoVisibility() }
    }
    var ikHeadPosition = SIMD3<Float>(0.0, 1.35, 0.0) {
        didSet { syncVRIKTargets() }
    }
    var ikLeftHandPosition = SIMD3<Float>(0.24, 1.05, 0.24) {
        didSet { syncVRIKTargets() }
    }
    var ikRightHandPosition = SIMD3<Float>(-0.24, 1.15, 0.26) {
        didSet { syncVRIKTargets() }
    }

    // MARK: - Lighting

    var lightAzimuth: Float = 39.0 {
        didSet { applyLighting() }
    }
    var lightElevation: Float = 32.0 {
        didSet { applyLighting() }
    }
    var lightIntensity: Float = 2400 {
        didSet { applyLighting() }
    }
    var fillLightIntensity: Float = 1000 {
        didSet { applyLighting() }
    }
    var lightColor: Color = .white {
        didSet { applyLighting() }
    }
    var showsLightGizmo = false {
        didSet { applyLighting() }
    }

    // MARK: - Expressions

    static let quickEmotions: [VRMExpressionPreset] = [
        .neutral, .happy, .surprised, .relaxed, .sad, .angry,
    ]

    static let editableExpressions: [VRMExpressionPreset] = [
        .happy, .angry, .sad, .relaxed, .surprised,
        .blink, .blinkLeft, .blinkRight,
        .aa, .ih, .ou, .ee, .oh,
    ]

    var activeQuickEmotion: VRMExpressionPreset = .neutral
    var expressionWeights: [VRMExpressionPreset: Float] = [:]

    // MARK: - LookAt

    var isLookAtEnabled = false {
        didSet { applyLookAt() }
    }
    var lookAtYaw: Float = 0.0 {
        didSet { applyLookAt() }
    }
    var lookAtPitch: Float = 0.0 {
        didSet { applyLookAt() }
    }

    // MARK: - SpringBone

    var isSpringBoneEnabled = true {
        didSet { applySpringBone() }
    }
    var showsSpringBoneGizmos = false {
        didSet { applyDebugVisualization() }
    }
    var windX: Float = 0.0 {
        didSet { applySpringBone() }
    }
    var windZ: Float = 0.0 {
        didSet { applySpringBone() }
    }

    // MARK: - Pose & Rendering Options

    var demoPose: DemoPose = .relaxed {
        didSet {
            if isVRIKEnabled {
                isVRIKEnabled = false
            } else {
                applyDemoPose()
            }
        }
    }
    var viewMode: VRMComponent.ViewMode = .thirdPerson {
        didSet { avatar?.vrm?.viewMode = viewMode }
    }
    var materialMode: VRMConfiguration.MaterialMode = .automatic
    var isOutlineEnabled = true

    // MARK: - Init

    init() {
        // Register VRIK to run strictly before VRMSystem so VRM NodeConstraints,
        // SpringBone physics, and skinned poses follow the IK-solved skeleton in the same frame.
        VRIKBeforeSystem<VRMSystem>.registerAll()

        sceneRoot = Entity()
        avatarAnchor = Entity()
        avatarAnchor.name = "AvatarAnchor"
        sceneRoot.addChild(avatarAnchor)

        sceneRoot.addChild(ikHeadGizmo)
        sceneRoot.addChild(ikLeftHandGizmo)
        sceneRoot.addChild(ikRightHandGizmo)

        cameraEntity = PerspectiveCamera()
        cameraEntity.camera.fieldOfViewInDegrees = 40

        setupLightingAndStage()
        updateCameraTransform()
    }

    private func setupLightingAndStage() {
        keyLight.name = "KeyLight"
        sceneRoot.addChild(keyLight)
        sceneRoot.addChild(lightGizmoEntity)

        fillLight.name = "FillLight"
        fillLight.light.color = .white
        fillLight.look(at: SIMD3<Float>(0, 1.0, 0), from: SIMD3<Float>(-2.0, 1.5, 1.5), relativeTo: nil)
        sceneRoot.addChild(fillLight)

        applyLighting()

        let stageMesh = MeshResource.generateCylinder(height: 0.012, radius: 0.75)
        let stageMaterial = SimpleMaterial(color: .init(white: 0.88, alpha: 0.45), isMetallic: false)
        let stageEntity = ModelEntity(mesh: stageMesh, materials: [stageMaterial])
        stageEntity.position = SIMD3<Float>(0, -0.006, 0)
        sceneRoot.addChild(stageEntity)
    }

    private static func makeIKGizmo(name: String, color: SimpleMaterial.Color) -> ModelEntity {
        let mesh = MeshResource.generateSphere(radius: 0.028)
        var mat = UnlitMaterial(color: color)
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.85))
        let entity = ModelEntity(mesh: mesh, materials: [mat])
        entity.name = name
        entity.isEnabled = false
        return entity
    }

    // MARK: - Loading

    func loadBundledSample(_ sample: BundledSample = .seedSan) async {
        selectedSample = sample
        guard let url = Bundle.main.url(forResource: sample.rawValue, withExtension: "vrm")
        else {
            errorMessage = "Bundled \(sample.rawValue).vrm was not found in app resources."
            return
        }

        currentSourceName = url.lastPathComponent
        await loadFromFileURL(url, requiresSecurityScope: false)
    }

    func loadImportedFile(from url: URL) async {
        selectedSample = nil
        currentSourceName = url.lastPathComponent
        await loadFromFileURL(url, requiresSecurityScope: true)
    }

    func reloadWithCurrentOptions() async {
        guard let data = currentData else {
            await loadBundledSample(selectedSample ?? .seedSan)
            return
        }
        await loadFromData(data)
    }

    private func loadFromFileURL(_ url: URL, requiresSecurityScope: Bool) async {
        isLoading = true
        errorMessage = nil

        do {
            let data: Data = try await Task.detached(priority: .userInitiated) {
                let accessed = requiresSecurityScope ? url.startAccessingSecurityScopedResource() : false
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                return try Data(contentsOf: url)
            }.value

            currentData = data
            await loadFromData(data)
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    private func loadFromData(_ data: Data) async {
        isLoading = true
        errorMessage = nil

        do {
            let configuration = VRMConfiguration(
                materialMode: materialMode,
                springBone: VRMSpringBoneConfiguration(
                    isEnabled: isSpringBoneEnabled,
                    externalForce: SIMD3<Float>(windX, 0, windZ)
                ),
                viewMode: viewMode,
                isOutlineEnabled: isOutlineEnabled
            )

            let loadedAvatar = try await Entity.loadVRM(data: data, configuration: configuration)

            for child in avatarAnchor.children {
                child.removeFromParent()
            }
            avatarAnchor.addChild(loadedAvatar)
            avatar = loadedAvatar
            validationReport = loadedAvatar.vrm.map { VRMValidator.validate($0.document) }

            // Calibrate default VRIK target positions to the avatar's actual rest proportions
            // and pre-attach VRIKComponent while the bone Entity hierarchy is still in pure T-pose.
            calibrateVRIKDefaults(for: loadedAvatar.vrm?.document)
            let mapping = makeVRIKMapping(for: loadedAvatar.vrm?.document)
            loadedAvatar.vrik = VRIKComponent(
                mapping: mapping,
                targets: makeVRIKTargets(
                    headPos: ikHeadPosition,
                    headRot: .identity,
                    leftPos: ikLeftHandPosition,
                    rightPos: ikRightHandPosition
                ),
                floorY: 0,
                isEnabled: false
            )

            reapplyComponentState()
            isLoading = false
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    private func calibrateVRIKDefaults(for document: VRMDocument?) {
        guard let document else { return }
        var graph = VRMNodeGraph(document: document)
        graph.updateWorldTransforms()

        let headPos: SIMD3<Float>
        if let headIdx = document.humanoid.nodeIndex(for: .head), headIdx < graph.nodeCount {
            headPos = graph.modelMatrices[headIdx].transformPoint(.zero)
        } else {
            headPos = SIMD3<Float>(0, 1.35, 0)
        }

        let chestY: Float
        if let shoulderIdx = document.humanoid.nodeIndex(for: .leftUpperArm), shoulderIdx < graph.nodeCount {
            chestY = graph.modelMatrices[shoulderIdx].transformPoint(.zero).y
        } else {
            chestY = headPos.y * 0.85
        }

        // VRM 1.0: +X is avatar's left, -X is avatar's right, +Z is forward.
        let lateralReach = max(0.18, headPos.y * 0.17)
        let forwardReach = max(0.20, headPos.y * 0.18)

        ikCalibratedHeadPos = headPos
        ikCalibratedLeftHandPos = SIMD3<Float>(lateralReach, chestY - 0.18, forwardReach)
        ikCalibratedRightHandPos = SIMD3<Float>(-lateralReach, chestY - 0.04, forwardReach + 0.04)

        ikHeadPosition = ikCalibratedHeadPos
        ikLeftHandPosition = ikCalibratedLeftHandPos
        ikRightHandPosition = ikCalibratedRightHandPos
    }

    // MARK: - Live Tick (Auto-Blink, Idle Sway, VRIK Demo, Wind Gust)

    func tickLiveDemos(elapsed: Float) {
        guard avatar != nil else { return }

        if isAutoBlinkEnabled {
            let cycle = elapsed.truncatingRemainder(dividingBy: 3.6)
            let manualBlink = expressionWeights[.blink] ?? 0
            let blinkWeight: Float
            if cycle < 0.08 {
                blinkWeight = cycle / 0.08
            } else if cycle < 0.16 {
                blinkWeight = 1.0 - (cycle - 0.08) / 0.08
            } else {
                blinkWeight = 0.0
            }
            avatar?.vrmExpressions?[.blink] = max(manualBlink, blinkWeight)
        }

        if isVRIKEnabled && isVRIKAutoDemoEnabled {
            // Gentle lateral sway (triggers procedural stepping) + waving right hand (-X) + relaxed left hand (+X)
            let swayX = sin(elapsed * 0.75) * 0.15
            let crouchY = sin(elapsed * 1.5) * 0.035
            let headPos = SIMD3<Float>(
                ikCalibratedHeadPos.x + swayX,
                ikCalibratedHeadPos.y + crouchY,
                ikCalibratedHeadPos.z + sin(elapsed * 0.5) * 0.05
            )
            let headRot = VRIKQuaternion(
                eulerYXZ: sin(elapsed * 0.85) * 0.24,
                pitch: sin(elapsed * 1.2) * 0.08,
                roll: sin(elapsed * 0.65) * 0.05
            )
            let rightPos = SIMD3<Float>(
                ikCalibratedRightHandPos.x + swayX - 0.04 + sin(elapsed * 3.0) * 0.09,
                ikCalibratedRightHandPos.y + 0.12 + cos(elapsed * 3.0) * 0.07,
                ikCalibratedRightHandPos.z + sin(elapsed * 1.1) * 0.04
            )
            let leftPos = SIMD3<Float>(
                ikCalibratedLeftHandPos.x + swayX,
                ikCalibratedLeftHandPos.y + sin(elapsed * 1.6) * 0.04,
                ikCalibratedLeftHandPos.z
            )
            applyVRIKTargets(headPos: headPos, headRot: headRot, leftPos: leftPos, rightPos: rightPos)
        } else if isAutoIdleEnabled {
            var pose = basePoseComponent(for: demoPose)
            let sway = sin(elapsed * 1.4)
            let breath = sin(elapsed * 2.2)
            pose[normalized: .spine] = simd_quatf(angle: breath * 0.03, axis: SIMD3<Float>(1, 0, 0))
            pose[normalized: .head] = simd_quatf(angle: sway * 0.16, axis: SIMD3<Float>(0, 1, 0))
                * simd_quatf(angle: sin(elapsed * 0.9) * 0.06, axis: SIMD3<Float>(0, 0, 1))
            if demoPose == .wave {
                pose[normalized: .rightLowerArm] = simd_quatf(
                    angle: -1.15 + sin(elapsed * 5.0) * 0.35,
                    axis: SIMD3<Float>(0, 0, 1)
                )
            } else if demoPose == .twist {
                pose[normalized: .rightLowerArm] = simd_quatf(
                    angle: sin(elapsed * 2.4) * 1.1,
                    axis: SIMD3<Float>(1, 0, 0)
                )
                pose[normalized: .leftLowerArm] = simd_quatf(
                    angle: -sin(elapsed * 2.4) * 1.1,
                    axis: SIMD3<Float>(1, 0, 0)
                )
            }
            avatar?.vrmHumanoidPose = pose
        }

        if isWindGustEnabled {
            let gustX = windX + sin(elapsed * 1.8) * 0.9 + cos(elapsed * 3.1) * 0.35
            let gustZ = windZ + cos(elapsed * 1.3) * 0.45
            avatar?.vrmSpringBone?.externalForce = SIMD3<Float>(gustX, 0, gustZ)
        }

        if isAutoOrbitLightEnabled {
            let rawDeg = (lightAzimuth + elapsed * 45.0).truncatingRemainder(dividingBy: 360.0)
            let wrappedDeg = rawDeg > 180.0 ? rawDeg - 360.0 : (rawDeg < -180.0 ? rawDeg + 360.0 : rawDeg)
            updateKeyLightTransform(azimuthDegrees: wrappedDeg, elevationDegrees: lightElevation)
        }
    }

    // MARK: - VRIK Controls

    func resetVRIKTargets() {
        ikHeadPosition = ikCalibratedHeadPos
        ikLeftHandPosition = ikCalibratedLeftHandPos
        ikRightHandPosition = ikCalibratedRightHandPos
        avatar?.vrik?.reset()
        syncVRIKTargets()
    }

    private func applyVRIKState() {
        guard let avatar else {
            updateVRIKGizmoVisibility()
            return
        }

        if isVRIKEnabled {
            avatar.vrmHumanoidPose = VRMHumanoidPoseComponent(readsExternalBoneTransforms: true, externalBoneReadScope: .humanoidOnly)
            var vrik = avatar.vrik ?? VRIKComponent(mapping: makeVRIKMapping(for: avatar.vrm?.document))
            vrik.configuration.locomotion.isEnabled = isVRIKLocomotionEnabled
            vrik.targets = makeVRIKTargets(
                headPos: ikHeadPosition,
                headRot: .identity,
                leftPos: ikLeftHandPosition,
                rightPos: ikRightHandPosition
            )
            vrik.isEnabled = true
            vrik.reset()
            avatar.vrik = vrik
            updateVRIKGizmoPositions(head: ikHeadPosition, left: ikLeftHandPosition, right: ikRightHandPosition)
        } else {
            avatar.vrik?.isEnabled = false
            applyDemoPose()
        }
        updateVRIKGizmoVisibility()
    }

    private func syncVRIKTargets() {
        guard isVRIKEnabled else { return }
        applyVRIKTargets(
            headPos: ikHeadPosition,
            headRot: .identity,
            leftPos: ikLeftHandPosition,
            rightPos: ikRightHandPosition
        )
    }

    private func applyVRIKTargets(
        headPos: SIMD3<Float>,
        headRot: VRIKQuaternion,
        leftPos: SIMD3<Float>,
        rightPos: SIMD3<Float>
    ) {
        guard let avatar, var vrik = avatar.vrik else { return }
        vrik.configuration.locomotion.isEnabled = isVRIKLocomotionEnabled
        vrik.targets = makeVRIKTargets(
            headPos: headPos,
            headRot: headRot,
            leftPos: leftPos,
            rightPos: rightPos
        )
        avatar.vrik = vrik
        updateVRIKGizmoPositions(head: headPos, left: leftPos, right: rightPos)
    }

    private func makeVRIKTargets(
        headPos: SIMD3<Float>,
        headRot: VRIKQuaternion,
        leftPos: SIMD3<Float>,
        rightPos: SIMD3<Float>
    ) -> VRIKTargets {
        VRIKTargets(
            head: VRIKTarget(position: headPos, rotation: headRot),
            leftHand: VRIKTarget(position: leftPos),
            rightHand: VRIKTarget(position: rightPos)
        )
    }

    private func updateVRIKGizmoPositions(head: SIMD3<Float>, left: SIMD3<Float>, right: SIMD3<Float>) {
        ikHeadGizmo.position = head
        ikLeftHandGizmo.position = left
        ikRightHandGizmo.position = right
    }

    private func updateVRIKGizmoVisibility() {
        let visible = isVRIKEnabled && showsVRIKTargetGizmos
        ikHeadGizmo.isEnabled = visible
        ikLeftHandGizmo.isEnabled = visible
        ikRightHandGizmo.isEnabled = visible
    }

    /// Maps `VRMDocument.humanoid` bone names into `VRIKRigMapping.custom` in the app layer,
    /// keeping the `VRIK` target completely decoupled from `VRMCore` and `VRMRealityKit`.
    private func makeVRIKMapping(for document: VRMDocument?) -> VRIKRigMapping {
        guard let document else { return .autoDetect }
        let pairs: [(VRIKJoint, VRMHumanoidBone)] = [
            (.hips, .hips), (.spine, .spine), (.chest, .chest), (.upperChest, .upperChest),
            (.neck, .neck), (.head, .head),
            (.leftShoulder, .leftShoulder), (.leftUpperArm, .leftUpperArm),
            (.leftLowerArm, .leftLowerArm), (.leftHand, .leftHand),
            (.rightShoulder, .rightShoulder), (.rightUpperArm, .rightUpperArm),
            (.rightLowerArm, .rightLowerArm), (.rightHand, .rightHand),
            (.leftUpperLeg, .leftUpperLeg), (.leftLowerLeg, .leftLowerLeg), (.leftFoot, .leftFoot),
            (.rightUpperLeg, .rightUpperLeg), (.rightLowerLeg, .rightLowerLeg), (.rightFoot, .rightFoot),
        ]
        var custom: [VRIKJoint: String] = [:]
        for (ikJoint, vrmBone) in pairs {
            if let nodeIdx = document.humanoid.humanBones[vrmBone],
               nodeIdx >= 0, nodeIdx < document.gltf.nodes.count {
                custom[ikJoint] = document.gltf.nodes[nodeIdx].name ?? "node_\(nodeIdx)"
            }
        }
        return custom.isEmpty ? .autoDetect : .custom(custom)
    }

    // MARK: - ECS Component Controls

    func selectQuickEmotion(_ preset: VRMExpressionPreset) {
        activeQuickEmotion = preset
        for emotion in Self.quickEmotions where emotion != .neutral {
            expressionWeights[emotion] = 0
            avatar?.vrmExpressions?[emotion] = 0
        }
        if preset != .neutral {
            expressionWeights[preset] = 1.0
            avatar?.vrmExpressions?[preset] = 1.0
        }
    }

    func setExpression(_ preset: VRMExpressionPreset, weight: Float) {
        expressionWeights[preset] = weight
        avatar?.vrmExpressions?[preset] = weight
        if weight > 0.01 && Self.quickEmotions.contains(preset) {
            activeQuickEmotion = preset
        }
    }

    func resetExpressions() {
        activeQuickEmotion = .neutral
        expressionWeights.removeAll()
        avatar?.vrmExpressions?.reset()
    }

    func applyDebugVisualization() {
        avatar?.vrmDebug = VRMDebugVisualizationComponent(
            showsSpringBoneJoints: showsSpringBoneGizmos,
            showsSpringBoneColliders: showsSpringBoneGizmos
        )
    }

    func resetSpringBones() {
        isWindGustEnabled = false
        windX = 0
        windZ = 0
        applySpringBone()
        avatar?.vrmSpringBone?.reset()
    }

    func applyCameraPreset(_ preset: CameraPreset) {
        switch preset {
        case .fullBody:
            cameraYaw = 0.0
            cameraPitch = 0.08
            cameraDistance = 2.4
            cameraTargetY = 1.0
        case .face:
            cameraYaw = 0.0
            cameraPitch = 0.02
            cameraDistance = 0.78
            cameraTargetY = 1.38
        case .side:
            cameraYaw = Float.pi * 0.42
            cameraPitch = 0.06
            cameraDistance = 2.0
            cameraTargetY = 1.05
        case .back:
            cameraYaw = Float.pi
            cameraPitch = 0.08
            cameraDistance = 2.1
            cameraTargetY = 1.05
        }
        updateCameraTransform()
    }

    func updateCameraTransform() {
        let clampedPitch = min(max(cameraPitch, -1.2), 1.2)
        let clampedDistance = min(max(cameraDistance, 0.45), 6.0)
        let target = SIMD3<Float>(0, cameraTargetY, 0)
        let offset = SIMD3<Float>(
            sin(cameraYaw) * cos(clampedPitch),
            sin(clampedPitch),
            cos(cameraYaw) * cos(clampedPitch)
        ) * clampedDistance
        cameraEntity.look(at: target, from: target + offset, relativeTo: nil)
    }

    private func reapplyComponentState() {
        guard avatar != nil else { return }
        avatar?.vrmExpressions?.reset()
        for (preset, weight) in expressionWeights where weight > 0 {
            avatar?.vrmExpressions?[preset] = weight
        }
        applyLookAt()
        applySpringBone()
        applyDebugVisualization()
        if isVRIKEnabled {
            applyVRIKState()
        } else {
            applyDemoPose()
        }
        avatar?.vrm?.viewMode = viewMode
    }

    private func applyLookAt() {
        avatar?.vrmLookAt?.isEnabled = isLookAtEnabled
        avatar?.vrmLookAt?.target = isLookAtEnabled
            ? .angles(yawDegrees: lookAtYaw, pitchDegrees: lookAtPitch)
            : .none
    }

    private func applySpringBone() {
        avatar?.vrmSpringBone?.isEnabled = isSpringBoneEnabled
        avatar?.vrmSpringBone?.externalForce = SIMD3<Float>(windX, 0, windZ)
    }

    func resetLighting() {
        isAutoOrbitLightEnabled = false
        lightAzimuth = 39.0
        lightElevation = 32.0
        lightIntensity = 2400
        fillLightIntensity = 1000
        lightColor = .white
        applyLighting()
    }

    private func applyLighting() {
        #if canImport(UIKit)
        keyLight.light.color = UIColor(lightColor)
        #elseif canImport(AppKit)
        keyLight.light.color = NSColor(lightColor)
        #endif
        keyLight.light.intensity = lightIntensity
        fillLight.light.intensity = fillLightIntensity
        updateKeyLightTransform(azimuthDegrees: lightAzimuth, elevationDegrees: lightElevation)
        lightGizmoEntity.isEnabled = showsLightGizmo
    }

    private func updateKeyLightTransform(azimuthDegrees: Float, elevationDegrees: Float) {
        let az = azimuthDegrees * .pi / 180.0
        let el = min(max(elevationDegrees, -85.0), 85.0) * .pi / 180.0
        let dir = SIMD3<Float>(
            sin(az) * cos(el),
            sin(el),
            cos(az) * cos(el)
        )
        let target = SIMD3<Float>(0, 1.0, 0)
        keyLight.look(at: target, from: target + dir * 4.0, relativeTo: nil)
        lightGizmoEntity.position = target + dir * 1.45
    }

    private func applyDemoPose() {
        avatar?.vrmHumanoidPose = basePoseComponent(for: demoPose)
    }

    private func basePoseComponent(for poseKind: DemoPose) -> VRMHumanoidPoseComponent {
        var pose = VRMHumanoidPoseComponent()

        switch poseKind {
        case .tPose:
            break
        case .relaxed:
            let armDown: Float = 1.15
            pose[normalized: .leftUpperArm] = simd_quatf(angle: -armDown, axis: SIMD3<Float>(0, 0, 1))
            pose[normalized: .rightUpperArm] = simd_quatf(angle: armDown, axis: SIMD3<Float>(0, 0, 1))
            pose[normalized: .leftLowerArm] = simd_quatf(angle: 0.12, axis: SIMD3<Float>(0, 1, 0))
            pose[normalized: .rightLowerArm] = simd_quatf(angle: -0.12, axis: SIMD3<Float>(0, 1, 0))
        case .wave:
            pose[normalized: .leftUpperArm] = simd_quatf(angle: -1.15, axis: SIMD3<Float>(0, 0, 1))
            pose[normalized: .rightUpperArm] = simd_quatf(angle: -0.55, axis: SIMD3<Float>(0, 0, 1))
            pose[normalized: .rightLowerArm] = simd_quatf(angle: -1.25, axis: SIMD3<Float>(0, 0, 1))
            pose[normalized: .head] = simd_quatf(angle: 0.12, axis: SIMD3<Float>(0, 0, 1))
        case .twist:
            pose[normalized: .leftUpperArm] = simd_quatf(angle: -0.35, axis: SIMD3<Float>(0, 0, 1))
            pose[normalized: .rightUpperArm] = simd_quatf(angle: 0.35, axis: SIMD3<Float>(0, 0, 1))
            pose[normalized: .leftLowerArm] = simd_quatf(angle: 0.95, axis: SIMD3<Float>(1, 0, 0))
            pose[normalized: .rightLowerArm] = simd_quatf(angle: -0.95, axis: SIMD3<Float>(1, 0, 0))
        }

        return pose
    }

    // MARK: - Diagnostics & Formatting

    var versionLabel: String {
        guard let version = vrm?.version else { return "—" }
        switch version {
        case .vrm0(let spec): return "VRM 0.x (\(spec))"
        case .vrm1(let spec): return "VRM 1.0 (\(spec))"
        }
    }

    var lookAtModeLabel: String {
        guard let lookAt = vrm?.document.lookAt else { return "—" }
        switch lookAt.type {
        case .bone: return "Bone"
        case .expression: return "Expression"
        }
    }

    var diagnosticsSummary: String {
        guard let doc = vrm?.document else { return "" }
        let bones = doc.humanoid.humanBones.count
        let exprs = doc.expressions.count
        let springs = doc.springBone.springs.count
        let constraints = doc.nodeConstraints.count
        return "\(versionLabel) • Bones \(bones) • Expr \(exprs) • Springs \(springs) • Constraints \(constraints)"
    }
}
