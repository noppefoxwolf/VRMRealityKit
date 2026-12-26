#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import RealityKit
import simd
import Testing
import VRMCore
@testable import VRMRealityKit

@Suite("VRM Visual Regression Tests", .serialized)
struct VRMVisualRegressionTests {
    private static let renderSize = CGSize(width: 384, height: 384)

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // VRMRealityKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private static var seedSanURL: URL {
        repoRoot.appendingPathComponent("Example/Example/Resources/Seed-san.vrm")
    }

    private static var snapshotsDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__")
    }

    private static var failureOutputDir: URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("VRMRealityKitVRT")
    }

    private static var isRecording: Bool {
        ProcessInfo.processInfo.environment["VRM_RECORD_VRT"] == "1"
    }

    // MARK: - Tests

    @Test("Seed-san face (MToon, opacity 1.0)")
    @MainActor
    func seedSanFaceMToonOpaque() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_face_mtoon_opaque")
    }

    @Test("Seed-san face (PBR, opacity 1.0)")
    @MainActor
    func seedSanFacePBROpaque() async throws {
        let image = try await renderSeedSan(
            materialMode: .standardOnly,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_face_pbr_opaque")
    }

    @Test("Seed-san full body (MToon, opacity 1.0)")
    @MainActor
    func seedSanFullBodyMToonOpaque() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.0, 2.3),
            cameraTarget: SIMD3<Float>(0, 0.9, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_fullBody_mtoon_opaque")
    }

    @Test("Seed-san depth interaction with scene objects (MToon, opacity 1.0)")
    @MainActor
    func seedSanDepthInteractionMToonOpaque() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.70),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: true
        )
        try assertSnapshot(image, named: "seedSan_depthInteraction_mtoon_opaque")
    }

    @Test("Seed-san face (MToon, OpacityComponent 0.5)")
    @MainActor
    func seedSanFaceMToonOpacity05() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: 0.5,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_face_mtoon_opacity05")
    }

    @Test("Seed-san face (PBR, OpacityComponent 0.5)")
    @MainActor
    func seedSanFacePBROpacity05() async throws {
        let image = try await renderSeedSan(
            materialMode: .standardOnly,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: 0.5,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_face_pbr_opacity05")
    }

    @Test("Seed-san back view: glass, emissive, matcap, outline (MToon, opacity 1.0)")
    @MainActor
    func seedSanBackMToonOpaque() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.25, -1.35),
            cameraTarget: SIMD3<Float>(0, 1.15, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_back_mtoon_opaque")
    }

    @Test("Seed-san expression: happy morph + textureTransform (MToon)")
    @MainActor
    func seedSanExpressionHappyMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmExpressions?[.happy] = 1.0
        }
        try assertSnapshot(image, named: "seedSan_expression_happy_mtoon")
    }

    @Test("Seed-san expression: blink morph (MToon)")
    @MainActor
    func seedSanExpressionBlinkMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmExpressions?[.blink] = 1.0
        }
        try assertSnapshot(image, named: "seedSan_expression_blink_mtoon")
    }

    @Test("Seed-san lookAt: expression-based eye gaze (MToon)")
    @MainActor
    func seedSanLookAtMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmLookAt?.target = .worldPosition(SIMD3<Float>(0.8, 1.48, 0.55))
        }
        try assertSnapshot(image, named: "seedSan_lookAt_mtoon")
    }

    @Test("Seed-san firstPerson viewMode hides thirdPersonOnly head/hair (MToon)")
    @MainActor
    func seedSanFirstPersonMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            viewMode: .firstPerson,
            cameraPos: SIMD3<Float>(0, 1.0, 2.3),
            cameraTarget: SIMD3<Float>(0, 0.9, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_firstPerson_mtoon")
    }

    @Test("Seed-san humanoid pose: normalized bone rotations & skinning (MToon)")
    @MainActor
    func seedSanPoseWaveMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.05, 2.3),
            cameraTarget: SIMD3<Float>(0, 0.95, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmHumanoidPose?[normalized: .spine] = simd_quatf(angle: 0.12, axis: SIMD3<Float>(0, 1, 0))
            avatar.vrmHumanoidPose?[normalized: .head] = simd_quatf(angle: -0.18, axis: SIMD3<Float>(0, 0, 1))
            avatar.vrmHumanoidPose?[normalized: .leftUpperArm] = simd_quatf(angle: -1.1, axis: SIMD3<Float>(0, 0, 1))
            avatar.vrmHumanoidPose?[normalized: .rightUpperArm] = simd_quatf(angle: 0.9, axis: SIMD3<Float>(0, 0, 1))
            avatar.vrmHumanoidPose?[normalized: .rightLowerArm] = simd_quatf(angle: 1.0, axis: SIMD3<Float>(0, 1, 0))
            avatar.vrmHumanoidPose?[normalized: .leftUpperLeg] = simd_quatf(angle: -0.25, axis: SIMD3<Float>(1, 0, 0))
            avatar.vrmHumanoidPose?[normalized: .leftLowerLeg] = simd_quatf(angle: 0.45, axis: SIMD3<Float>(1, 0, 0))
        }
        try assertSnapshot(image, named: "seedSan_pose_wave_mtoon")
    }

    @Test("Seed-san SpringBone: deterministic wind deflection (MToon, back view)")
    @MainActor
    func seedSanSpringBoneWindMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            updateMode: .manual,
            cameraPos: SIMD3<Float>(0, 1.25, -1.35),
            cameraTarget: SIMD3<Float>(0, 1.15, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmSpringBone?.externalForce = SIMD3<Float>(2.5, 0.0, 0.0)
            for _ in 0..<30 {
                avatar.updateVRM(deltaTime: 1.0 / 60.0)
            }
        }
        try assertSnapshot(image, named: "seedSan_springBone_wind_mtoon")
    }

    @Test("Seed-san back expression: angry textureTransform on robo_face (MToon)")
    @MainActor
    func seedSanBackExpressionAngryMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.15, -1.05),
            cameraTarget: SIMD3<Float>(0, 1.10, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmExpressions?[.angry] = 1.0
        }
        try assertSnapshot(image, named: "seedSan_back_expression_angry_mtoon")
    }

    @Test("Seed-san lighting: manual warm side light shading ramp (MToon)")
    @MainActor
    func seedSanLightingSideWarmMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmLighting?.tracksSceneDirectionalLight = false
            avatar.vrmLighting?.lightDirection = simd_normalize(SIMD3<Float>(-1.0, 0.2, 0.2))
            avatar.vrmLighting?.lightColor = SIMD3<Float>(1.0, 0.72, 0.45)
            avatar.vrmLighting?.lightIntensity = 1.15
        }
        try assertSnapshot(image, named: "seedSan_lighting_sideWarm_mtoon")
    }

    @Test("Seed-san outline disabled (MToon)")
    @MainActor
    func seedSanNoOutlineMToon() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            isOutlineEnabled: false,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        )
        try assertSnapshot(image, named: "seedSan_noOutline_mtoon")
    }

    @Test("Seed-san VRMOpacityComponent 0.5 front face (unified MToon+PBR dither)")
    @MainActor
    func seedSanVRMOpacity05Front() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.48, 0.55),
            cameraTarget: SIMD3<Float>(0, 1.46, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmOpacity?.opacity = 0.5
        }
        try assertSnapshot(image, named: "seedSan_vrmOpacity05_front")
    }

    @Test("Seed-san VRMOpacityComponent 0.5 back view (unified MToon+PBR dither)")
    @MainActor
    func seedSanVRMOpacity05Back() async throws {
        let image = try await renderSeedSan(
            materialMode: .automatic,
            cameraPos: SIMD3<Float>(0, 1.25, -1.35),
            cameraTarget: SIMD3<Float>(0, 1.15, 0),
            opacity: nil,
            addDepthReferenceObjects: false
        ) { avatar in
            avatar.vrmOpacity?.opacity = 0.5
        }
        try assertSnapshot(image, named: "seedSan_vrmOpacity05_back")
    }

    // MARK: - Shared Offscreen Renderer

    @MainActor
    private final class Renderer {
        static let shared = Renderer()

        let window: NSWindow
        let arView: ARView
        let anchor: AnchorEntity
        let camera: PerspectiveCamera
        let light: DirectionalLight

        private init() {
            let frame = CGRect(origin: .zero, size: VRMVisualRegressionTests.renderSize)
            arView = ARView(frame: frame)
            arView.environment.background = .color(NSColor(red: 0.25, green: 0.25, blue: 0.25, alpha: 1.0))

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
            light.look(at: .zero, from: SIMD3<Float>(1.0, 1.5, 1.5), relativeTo: nil)
            anchor.addChild(light)
        }
    }

    // MARK: - Rendering Harness

    @MainActor
    private func renderSeedSan(
        materialMode: VRMConfiguration.MaterialMode,
        viewMode: VRMComponent.ViewMode = .thirdPerson,
        updateMode: VRMComponent.UpdateMode = .automatic,
        isOutlineEnabled: Bool = true,
        cameraPos: SIMD3<Float>,
        cameraTarget: SIMD3<Float>,
        opacity: Float?,
        addDepthReferenceObjects: Bool,
        configureAvatar: ((Entity) -> Void)? = nil
    ) async throws -> CGImage {
        let renderer = Renderer.shared
        renderer.camera.position = cameraPos
        renderer.camera.look(at: cameraTarget, from: cameraPos, relativeTo: nil)

        let stage = Entity()
        renderer.anchor.addChild(stage)
        defer { stage.removeFromParent() }

        var config = VRMConfiguration.default
        config.materialMode = materialMode
        config.viewMode = viewMode
        config.updateMode = updateMode
        config.isOutlineEnabled = isOutlineEnabled
        let avatar = try await Entity.loadVRM(contentsOf: Self.seedSanURL, configuration: config)
        if let opacity {
            avatar.components.set(OpacityComponent(opacity: opacity))
        }
        configureAvatar?(avatar)
        stage.addChild(avatar)

        if addDepthReferenceObjects {
            // Red bar in front of the avatar's cheek
            let frontBar = ModelEntity(
                mesh: .generateBox(width: 0.28, height: 0.025, depth: 0.025),
                materials: [UnlitMaterial(color: .red)]
            )
            frontBar.position = SIMD3<Float>(0, 1.40, 0.20)
            stage.addChild(frontBar)

            // Blue bar behind the avatar's head
            let backBar = ModelEntity(
                mesh: .generateBox(width: 0.50, height: 0.04, depth: 0.025),
                materials: [UnlitMaterial(color: .blue)]
            )
            backBar.position = SIMD3<Float>(0, 1.48, -0.20)
            stage.addChild(backBar)
        }

        // Wait a few frames for skinning, materials, and shadows to settle
        try await Task.sleep(for: .milliseconds(200))

        let nsImage: NSImage = await withCheckedContinuation { cont in
            renderer.arView.snapshot(saveToHDR: false) { img in
                cont.resume(returning: img ?? NSImage())
            }
        }
        var rect = CGRect(origin: .zero, size: Self.renderSize)
        guard let cgImage = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw NSError(domain: "VRMVisualRegressionTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to obtain CGImage from ARView.snapshot",
            ])
        }
        return cgImage
    }

    // MARK: - Snapshot Assertion & Image Diff

    private func assertSnapshot(
        _ actual: CGImage,
        named name: String,
        maxMeanAbsoluteError: Double = 2.0,
        maxDiffPixelRatio: Double = 0.01,
        perChannelTolerance: Int = 8,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let snapshotURL = Self.snapshotsDir.appendingPathComponent("\(name).png")

        if Self.isRecording {
            try FileManager.default.createDirectory(at: Self.snapshotsDir, withIntermediateDirectories: true)
            try writePNG(actual, to: snapshotURL)
            return
        }

        guard FileManager.default.fileExists(atPath: snapshotURL.path),
              let expected = loadPNG(from: snapshotURL) else {
            Issue.record(
                "Missing reference snapshot at \(snapshotURL.path). Run with VRM_RECORD_VRT=1 to record baselines.",
                sourceLocation: sourceLocation
            )
            return
        }

        let actualBytes = try rgbaBytes(from: actual)
        let expectedBytes = try rgbaBytes(from: expected)

        guard actual.width == expected.width, actual.height == expected.height,
              actualBytes.count == expectedBytes.count else {
            Issue.record(
                "Snapshot dimension mismatch for '\(name)': actual \(actual.width)x\(actual.height) vs expected \(expected.width)x\(expected.height)",
                sourceLocation: sourceLocation
            )
            return
        }

        let pixelCount = actual.width * actual.height
        var totalAbsDiff: Int64 = 0
        var diffPixels = 0
        var diffBytes = [UInt8](repeating: 0, count: actualBytes.count)

        for p in 0..<pixelCount {
            let base = p * 4
            let dr = abs(Int(actualBytes[base]) - Int(expectedBytes[base]))
            let dg = abs(Int(actualBytes[base + 1]) - Int(expectedBytes[base + 1]))
            let db = abs(Int(actualBytes[base + 2]) - Int(expectedBytes[base + 2]))
            totalAbsDiff += Int64(dr + dg + db)
            let maxDelta = max(dr, max(dg, db))
            if maxDelta > perChannelTolerance {
                diffPixels += 1
                diffBytes[base] = 255
                diffBytes[base + 1] = 0
                diffBytes[base + 2] = 255
                diffBytes[base + 3] = 255
            } else {
                diffBytes[base] = UInt8(min(maxDelta * 8, 255))
                diffBytes[base + 1] = UInt8(min(maxDelta * 8, 255))
                diffBytes[base + 2] = UInt8(min(maxDelta * 8, 255))
                diffBytes[base + 3] = 255
            }
        }

        let mae = Double(totalAbsDiff) / Double(pixelCount * 3)
        let diffRatio = Double(diffPixels) / Double(pixelCount)

        if mae > maxMeanAbsoluteError || diffRatio > maxDiffPixelRatio {
            try? FileManager.default.createDirectory(at: Self.failureOutputDir, withIntermediateDirectories: true)
            let actualOut = Self.failureOutputDir.appendingPathComponent("\(name)_actual.png")
            let diffOut = Self.failureOutputDir.appendingPathComponent("\(name)_diff.png")
            try? writePNG(actual, to: actualOut)
            if let diffImage = makeCGImage(rgbaBytes: diffBytes, width: actual.width, height: actual.height) {
                try? writePNG(diffImage, to: diffOut)
            }
            Issue.record(
                "Visual regression in '\(name)': MAE=\(String(format: "%.3f", mae)) (max \(maxMeanAbsoluteError)), diffRatio=\(String(format: "%.4f", diffRatio)) (max \(maxDiffPixelRatio)). Saved actual/diff to \(Self.failureOutputDir.path)",
                sourceLocation: sourceLocation
            )
        }
    }

    private func rgbaBytes(from image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "VRMVisualRegressionTests", code: 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private func makeCGImage(rgbaBytes: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(rgbaBytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "VRMVisualRegressionTests", code: 3)
        }
        try data.write(to: url)
    }

    private func loadPNG(from url: URL) -> CGImage? {
        guard let nsImage = NSImage(contentsOf: url) else { return nil }
        var rect = CGRect(origin: .zero, size: nsImage.size)
        return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}
#endif
