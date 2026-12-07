import Foundation

/// Target specification for VRM eye gaze (`VRMLookAtRuntime`).
public enum VRMLookAtTarget: Sendable, Equatable {
    case none
    /// Explicit yaw (+left / -right) and pitch (+up / -down) angles in degrees.
    case angles(yawDegrees: Float, pitchDegrees: Float)
    /// World-space 3D position for the avatar's eyes to track.
    case worldPosition(SIMD3<Float>)
}

/// Evaluates VRM 1.0 LookAt (both `.bone` and `.expression` modes).
public struct VRMLookAtRuntime: Sendable {
    public let lookAt: VRMLookAt
    public let headNode: Int?
    public let leftEyeNode: Int?
    public let rightEyeNode: Int?
    public var target: VRMLookAtTarget = .none

    public init(
        lookAt: VRMLookAt,
        headNode: Int?,
        leftEyeNode: Int?,
        rightEyeNode: Int?
    ) {
        self.lookAt = lookAt
        self.headNode = headNode
        self.leftEyeNode = leftEyeNode
        self.rightEyeNode = rightEyeNode
    }

    /// Computes yaw/pitch and applies eye bone rotations (in `.bone` mode) or returns
    /// LookAt expression weights (in `.expression` mode).
    @discardableResult
    public func apply(
        to graph: inout VRMNodeGraph,
        multiplier: Float = 1.0
    ) -> [VRMExpressionPreset: Float] {
        let clampedMul = min(max(multiplier, 0), 1)
        guard clampedMul > 0 else { return [:] }

        let (rawYaw, rawPitch): (Float, Float)
        switch target {
        case .none:
            return [:]
        case .angles(let yaw, let pitch):
            rawYaw = yaw
            rawPitch = pitch
        case .worldPosition(let worldTarget):
            guard let headIdx = headNode, headIdx < graph.nodeCount else { return [:] }
            let headWorldPos = graph.worldPosition(of: headIdx)
            let headWorldRot = graph.worldRotation(of: headIdx)
            let eyeOrigin = headWorldPos + headWorldRot.act(lookAt.offsetFromHeadBone)
            let worldDir = worldTarget - eyeOrigin
            guard vrmLengthSquared(worldDir) > 1e-8 else { return [:] }
            // Transform direction into head-local space (+Z forward, +X avatar left, +Y up)
            let localDir = headWorldRot.inverse.act(worldDir)
            let yawRad = atan2(localDir.x, localDir.z)
            let horizDist = sqrt(localDir.x * localDir.x + localDir.z * localDir.z)
            let pitchRad = atan2(localDir.y, max(horizDist, 1e-6))
            rawYaw = yawRad * (180.0 / .pi)
            rawPitch = pitchRad * (180.0 / .pi)
        }

        let yaw = rawYaw * clampedMul
        let pitch = rawPitch * clampedMul

        switch lookAt.type {
        case .bone:
            applyBoneLookAt(yawDegrees: yaw, pitchDegrees: pitch, to: &graph)
            return [:]
        case .expression:
            return computeExpressionWeights(yawDegrees: yaw, pitchDegrees: pitch)
        }
    }

    private func applyBoneLookAt(yawDegrees: Float, pitchDegrees: Float, to graph: inout VRMNodeGraph) {
        let degToRad: Float = .pi / 180.0

        // Pitch: positive pitch = looking up -> negative X rotation in right-handed (+Y up, +Z forward)
        let mappedPitchDeg: Float
        if pitchDegrees >= 0 {
            mappedPitchDeg = -lookAt.rangeMapVerticalUp.evaluate(degrees: pitchDegrees)
        } else {
            mappedPitchDeg = lookAt.rangeMapVerticalDown.evaluate(degrees: -pitchDegrees)
        }

        // Left eye: +yaw (looking left) is outer; -yaw (looking right) is inner
        if let leftIdx = leftEyeNode, leftIdx < graph.nodeCount {
            let leftYawDeg: Float
            if yawDegrees >= 0 {
                leftYawDeg = lookAt.rangeMapHorizontalOuter.evaluate(degrees: yawDegrees)
            } else {
                leftYawDeg = -lookAt.rangeMapHorizontalInner.evaluate(degrees: -yawDegrees)
            }
            let rot = VRMQuaternion(eulerYXZ: leftYawDeg * degToRad, pitch: mappedPitchDeg * degToRad)
            graph.localTransforms[leftIdx].rotation = (graph.restTransforms[leftIdx].rotation * rot).normalized
        }

        // Right eye: +yaw (looking left) is inner; -yaw (looking right) is outer
        if let rightIdx = rightEyeNode, rightIdx < graph.nodeCount {
            let rightYawDeg: Float
            if yawDegrees >= 0 {
                rightYawDeg = lookAt.rangeMapHorizontalInner.evaluate(degrees: yawDegrees)
            } else {
                rightYawDeg = -lookAt.rangeMapHorizontalOuter.evaluate(degrees: -yawDegrees)
            }
            let rot = VRMQuaternion(eulerYXZ: rightYawDeg * degToRad, pitch: mappedPitchDeg * degToRad)
            graph.localTransforms[rightIdx].rotation = (graph.restTransforms[rightIdx].rotation * rot).normalized
        }

        graph.updateWorldTransforms()
    }

    private func computeExpressionWeights(yawDegrees: Float, pitchDegrees: Float) -> [VRMExpressionPreset: Float] {
        var weights: [VRMExpressionPreset: Float] = [:]
        if yawDegrees > 0 {
            weights[.lookLeft] = min(max(lookAt.rangeMapHorizontalOuter.evaluate(degrees: yawDegrees), 0), 1)
        } else if yawDegrees < 0 {
            weights[.lookRight] = min(max(lookAt.rangeMapHorizontalOuter.evaluate(degrees: -yawDegrees), 0), 1)
        }
        if pitchDegrees > 0 {
            weights[.lookUp] = min(max(lookAt.rangeMapVerticalUp.evaluate(degrees: pitchDegrees), 0), 1)
        } else if pitchDegrees < 0 {
            weights[.lookDown] = min(max(lookAt.rangeMapVerticalDown.evaluate(degrees: -pitchDegrees), 0), 1)
        }
        return weights
    }
}
