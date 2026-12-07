import Foundation
import Observation
import RealityKit
import simd
import VRMRealityKit

enum MaterialStrategyOption: String, CaseIterable, Identifiable {
    case automatic = "Automatic (MToon)"
    case standardOnly = "Standard (PBR)"

    var id: String { rawValue }

    var strategy: VRMMaterialStrategy {
        switch self {
        case .automatic: .automatic
        case .standardOnly: .standardOnly
        }
    }
}

enum ViewModeOption: String, CaseIterable, Identifiable {
    case thirdPerson = "Third Person"
    case firstPerson = "First Person"

    var id: String { rawValue }

    var viewMode: VRMViewMode {
        switch self {
        case .thirdPerson: .thirdPerson
        case .firstPerson: .firstPerson
        }
    }
}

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

    // MARK: - Loaded Model State

    private(set) var model: VRMModel?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var currentSourceName = "Seed-san.vrm"
    private var currentData: Data?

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
    var viewMode: ViewModeOption = .thirdPerson {
        didSet { model?.controller.viewMode = viewMode.viewMode }
    }
    var materialStrategy: MaterialStrategyOption = .automatic
    var enableOutline = true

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
            let options = VRMLoadOptions(
                materialStrategy: materialStrategy.strategy,
                springBoneConfiguration: VRMSpringBoneConfiguration(
                    isEnabled: isSpringBoneEnabled,
                    externalForce: SIMD3<Float>(windX, 0, windZ)
                ),
                initialViewMode: viewMode.viewMode,
                enableOutline: enableOutline,
                autoRegisterSystem: true
            )

            let loaded = try await VRMLoader.load(data: data, options: options)

            for child in avatarAnchor.children {
                child.removeFromParent()
            }
            avatarAnchor.addChild(loaded.entity)
            model = loaded

            reapplyControllerState()
            isLoading = false
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Controller Controls

    func setExpression(_ preset: VRMExpressionPreset, weight: Float) {
        expressionWeights[preset] = weight
        model?.controller.setExpression(preset, weight: weight)
    }

    func resetExpressions() {
        expressionWeights.removeAll()
        model?.controller.resetExpressions()
    }

    func resetSpringBones() {
        windX = 0
        windZ = 0
        applySpringBone()
        model?.controller.resetSpringBones()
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

    private func reapplyControllerState() {
        guard let controller = model?.controller else { return }
        controller.resetExpressions()
        for (preset, weight) in expressionWeights where weight > 0 {
            controller.setExpression(preset, weight: weight)
        }
        applyLookAt()
        applySpringBone()
        applyDemoPose()
        controller.viewMode = viewMode.viewMode
    }

    private func applyLookAt() {
        guard let controller = model?.controller else { return }
        if isLookAtEnabled {
            controller.lookAtTarget = .angles(yawDegrees: lookAtYaw, pitchDegrees: lookAtPitch)
        } else {
            controller.lookAtTarget = .none
        }
    }

    private func applySpringBone() {
        guard let controller = model?.controller else { return }
        controller.springBoneConfiguration.isEnabled = isSpringBoneEnabled
        controller.springBoneConfiguration.externalForce = SIMD3<Float>(windX, 0, windZ)
    }

    private func applyDemoPose() {
        guard let controller = model?.controller else { return }
        controller.clearHumanoidPose()

        switch demoPose {
        case .tPose:
            break
        case .relaxed:
            let armDown: Float = 1.15
            controller.setNormalizedBoneRotation(.leftUpperArm, simd_quatf(angle: -armDown, axis: SIMD3<Float>(0, 0, 1)))
            controller.setNormalizedBoneRotation(.rightUpperArm, simd_quatf(angle: armDown, axis: SIMD3<Float>(0, 0, 1)))
            controller.setNormalizedBoneRotation(.leftLowerArm, simd_quatf(angle: 0.12, axis: SIMD3<Float>(0, 1, 0)))
            controller.setNormalizedBoneRotation(.rightLowerArm, simd_quatf(angle: -0.12, axis: SIMD3<Float>(0, 1, 0)))
        case .wave:
            controller.setNormalizedBoneRotation(.leftUpperArm, simd_quatf(angle: -1.15, axis: SIMD3<Float>(0, 0, 1)))
            controller.setNormalizedBoneRotation(.rightUpperArm, simd_quatf(angle: -0.55, axis: SIMD3<Float>(0, 0, 1)))
            controller.setNormalizedBoneRotation(.rightLowerArm, simd_quatf(angle: -1.25, axis: SIMD3<Float>(0, 0, 1)))
            controller.setNormalizedBoneRotation(.head, simd_quatf(angle: 0.12, axis: SIMD3<Float>(0, 0, 1)))
        }
    }

    // MARK: - Formatting Helpers

    var versionLabel: String {
        guard let version = model?.version else { return "—" }
        switch version {
        case .vrm0(let spec): return "VRM 0.x (\(spec))"
        case .vrm1(let spec): return "VRM 1.0 (\(spec))"
        }
    }
}
