import Foundation
import Observation
import RealityKit
import simd
import VRMRealityKit

enum DemoPose: String, CaseIterable, Identifiable {
    case relaxed = "Relaxed"
    case tPose = "T-Pose"
    case wave = "Wave"

    var id: String { rawValue }
}

@MainActor
@Observable
final class VRMViewerViewModel {
    // MARK: - Scene Entities

    let sceneRoot: Entity
    let cameraEntity: PerspectiveCamera
    private let avatarAnchor: Entity

    // MARK: - Loaded Avatar State

    private(set) var avatar: Entity?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var currentSourceName = "Seed-san.vrm"
    private var currentData: Data?

    var vrm: VRMComponent? { avatar?.vrm }

    // MARK: - Orbit Camera State

    var cameraYaw: Float = 0.0
    var cameraPitch: Float = 0.08
    var cameraDistance: Float = 2.4
    var cameraTargetY: Float = 1.0

    // MARK: - Expressions

    static let editableExpressions: [VRMExpressionPreset] = [
        .happy, .angry, .sad, .relaxed, .surprised,
        .blink, .blinkLeft, .blinkRight,
        .aa, .ih, .ou, .ee, .oh,
    ]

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
    var windX: Float = 0.0 {
        didSet { applySpringBone() }
    }
    var windZ: Float = 0.0 {
        didSet { applySpringBone() }
    }

    // MARK: - Pose & Rendering Options

    var demoPose: DemoPose = .relaxed {
        didSet { applyDemoPose() }
    }
    var viewMode: VRMComponent.ViewMode = .thirdPerson {
        didSet { avatar?.vrm?.viewMode = viewMode }
    }
    var materialMode: VRMConfiguration.MaterialMode = .automatic
    var isOutlineEnabled = true

    // MARK: - Init

    init() {
        sceneRoot = Entity()
        avatarAnchor = Entity()
        avatarAnchor.name = "AvatarAnchor"
        sceneRoot.addChild(avatarAnchor)

        cameraEntity = PerspectiveCamera()
        cameraEntity.camera.fieldOfViewInDegrees = 40

        setupLightingAndStage()
        updateCameraTransform()
    }

    private func setupLightingAndStage() {
        let keyLight = DirectionalLight()
        keyLight.light.color = .white
        keyLight.light.intensity = 2200
        keyLight.look(at: SIMD3<Float>(0, 1.0, 0), from: SIMD3<Float>(2.0, 3.0, 2.5), relativeTo: nil)
        sceneRoot.addChild(keyLight)

        let fillLight = DirectionalLight()
        fillLight.light.color = .white
        fillLight.light.intensity = 900
        fillLight.look(at: SIMD3<Float>(0, 1.0, 0), from: SIMD3<Float>(-2.0, 1.5, 1.5), relativeTo: nil)
        sceneRoot.addChild(fillLight)

        let stageMesh = MeshResource.generateCylinder(height: 0.012, radius: 0.75)
        let stageMaterial = SimpleMaterial(color: .init(white: 0.88, alpha: 0.55), isMetallic: false)
        let stageEntity = ModelEntity(mesh: stageMesh, materials: [stageMaterial])
        stageEntity.position = SIMD3<Float>(0, -0.006, 0)
        sceneRoot.addChild(stageEntity)
    }

    // MARK: - Loading

    func loadBundledSample() async {
        guard let url = Bundle.module.url(forResource: "Seed-san", withExtension: "vrm")
            ?? Bundle.main.url(forResource: "Seed-san", withExtension: "vrm")
        else {
            errorMessage = "Bundled Seed-san.vrm was not found in app resources."
            return
        }

        currentSourceName = url.lastPathComponent
        await loadFromFileURL(url, requiresSecurityScope: false)
    }

    func loadImportedFile(from url: URL) async {
        currentSourceName = url.lastPathComponent
        await loadFromFileURL(url, requiresSecurityScope: true)
    }

    func reloadWithCurrentOptions() async {
        guard let data = currentData else {
            await loadBundledSample()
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

            reapplyComponentState()
            isLoading = false
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - ECS Component Controls

    func setExpression(_ preset: VRMExpressionPreset, weight: Float) {
        expressionWeights[preset] = weight
        avatar?.vrmExpressions?[preset] = weight
    }

    func resetExpressions() {
        expressionWeights.removeAll()
        avatar?.vrmExpressions?.reset()
    }

    func resetSpringBones() {
        windX = 0
        windZ = 0
        applySpringBone()
        avatar?.vrmSpringBone?.reset()
    }

    func resetCamera() {
        cameraYaw = 0.0
        cameraPitch = 0.08
        cameraDistance = 2.4
        cameraTargetY = 1.0
        updateCameraTransform()
    }

    func updateCameraTransform() {
        let clampedPitch = min(max(cameraPitch, -1.2), 1.2)
        let clampedDistance = min(max(cameraDistance, 0.6), 6.0)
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
        applyDemoPose()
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

    private func applyDemoPose() {
        var pose = VRMHumanoidPoseComponent()

        switch demoPose {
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
        }

        avatar?.vrmHumanoidPose = pose
    }

    // MARK: - Formatting Helpers

    var versionLabel: String {
        guard let version = vrm?.version else { return "—" }
        switch version {
        case .vrm0(let spec): return "VRM 0.x (\(spec))"
        case .vrm1(let spec): return "VRM 1.0 (\(spec))"
        }
    }
}
