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
    public let headRestModelRotation: VRMQuaternion
    public let leftEyeRestModelRotation: VRMQuaternion
    public let leftEyeParentRestModelRotation: VRMQuaternion
    public let rightEyeRestModelRotation: VRMQuaternion
    public let rightEyeParentRestModelRotation: VRMQuaternion
    public var target: VRMLookAtTarget = .none

    public init(
        lookAt: VRMLookAt,
        headNode: Int?,
        leftEyeNode: Int?,
        rightEyeNode: Int?,
        restGraph: VRMNodeGraph? = nil
    ) {
        self.lookAt = lookAt
        self.headNode = headNode
        self.leftEyeNode = leftEyeNode
        self.rightEyeNode = rightEyeNode

        if let graph = restGraph {
            self.headRestModelRotation = Self.modelRotation(of: headNode, in: graph)
            self.leftEyeRestModelRotation = Self.modelRotation(of: leftEyeNode, in: graph)
            self.leftEyeParentRestModelRotation = Self.parentModelRotation(of: leftEyeNode, in: graph)
            self.rightEyeRestModelRotation = Self.modelRotation(of: rightEyeNode, in: graph)
            self.rightEyeParentRestModelRotation = Self.parentModelRotation(of: rightEyeNode, in: graph)
        } else {
            self.headRestModelRotation = .identity
            self.leftEyeRestModelRotation = .identity
            self.leftEyeParentRestModelRotation = .identity
            self.rightEyeRestModelRotation = .identity
            self.rightEyeParentRestModelRotation = .identity
        }
    }

    private static func modelRotation(of nodeIndex: Int?, in graph: VRMNodeGraph) -> VRMQuaternion {
        guard let idx = nodeIndex, idx >= 0, idx < graph.nodeCount else { return .identity }
        return graph.modelMatrices[idx].decomposedTransform().rotation.normalized
    }

    private static func parentModelRotation(of nodeIndex: Int?, in graph: VRMNodeGraph) -> VRMQuaternion {
        guard let idx = nodeIndex, idx >= 0, idx < graph.nodeCount,
              let parent = graph.parents[idx], parent >= 0, parent < graph.nodeCount else {
            return .identity
        }
        return graph.modelMatrices[parent].decomposedTransform().rotation.normalized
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
            guard let headIdx = headNode, headIdx >= 0, headIdx < graph.nodeCount else { return [:] }
            // LookAt origin in world space (respecting node scale)
            let eyeOrigin = graph.worldMatrices[headIdx].transformPoint(lookAt.offsetFromHeadBone)
            let worldDir = worldTarget - eyeOrigin
            guard vrmLengthSquared(worldDir) > 1e-8 else { return [:] }
            // LookAt space removes head's rest model rotation so +Z is always avatar forward
            let headWorldRot = graph.worldRotation(of: headIdx)
            let lookAtWorldRot = (headWorldRot * headRestModelRotation.inverse).normalized
            let localDir = lookAtWorldRot.inverse.act(worldDir)
            let yawRad = atan2(localDir.x, localDir.z)
            let horizDist = sqrt(localDir.x * localDir.x + localDir.z * localDir.z)
            let pitchRad = atan2(localDir.y, max(horizDist, 1e-6))
            rawYaw = yawRad * (180.0 / .pi)
            rawPitch = pitchRad * (180.0 / .pi)
        }

        switch lookAt.type {
        case .bone:
            applyBoneLookAt(yawDegrees: rawYaw, pitchDegrees: rawPitch, multiplier: clampedMul, to: &graph)
            return [:]
        case .expression:
            let rawWeights = computeExpressionWeights(yawDegrees: rawYaw, pitchDegrees: rawPitch)
            if clampedMul >= 1.0 { return rawWeights }
            var scaled: [VRMExpressionPreset: Float] = [:]
            for (preset, w) in rawWeights {
                let s = w * clampedMul
                if s > 0 { scaled[preset] = s }
            }
            return scaled
        }
    }

    private func applyBoneLookAt(
        yawDegrees: Float,
        pitchDegrees: Float,
        multiplier: Float,
        to graph: inout VRMNodeGraph
    ) {
        let degToRad: Float = .pi / 180.0

        // Apply RangeMap first, then attenuate post-RangeMap output by overrideLookAt multiplier
        let mappedPitchDeg: Float
        if pitchDegrees >= 0 {
            mappedPitchDeg = -lookAt.rangeMapVerticalUp.evaluate(degrees: pitchDegrees) * multiplier
        } else {
            mappedPitchDeg = lookAt.rangeMapVerticalDown.evaluate(degrees: -pitchDegrees) * multiplier
        }

        // Left eye: +yaw (looking left) is outer; -yaw (looking right) is inner
        if let leftIdx = leftEyeNode, leftIdx >= 0, leftIdx < graph.nodeCount {
            let leftYawDeg: Float
            if yawDegrees >= 0 {
                leftYawDeg = lookAt.rangeMapHorizontalOuter.evaluate(degrees: yawDegrees) * multiplier
            } else {
                leftYawDeg = -lookAt.rangeMapHorizontalInner.evaluate(degrees: -yawDegrees) * multiplier
            }
            let normRot = VRMQuaternion(eulerYXZ: leftYawDeg * degToRad, pitch: mappedPitchDeg * degToRad)
            let localRot = (leftEyeParentRestModelRotation.inverse * normRot * leftEyeRestModelRotation).normalized
            graph.localTransforms[leftIdx].rotation = localRot
            graph.updateWorldTransforms(from: leftIdx)
        }

        // Right eye: +yaw (looking left) is inner; -yaw (looking right) is outer
        if let rightIdx = rightEyeNode, rightIdx >= 0, rightIdx < graph.nodeCount {
            let rightYawDeg: Float
            if yawDegrees >= 0 {
                rightYawDeg = lookAt.rangeMapHorizontalInner.evaluate(degrees: yawDegrees) * multiplier
            } else {
                rightYawDeg = -lookAt.rangeMapHorizontalOuter.evaluate(degrees: -yawDegrees) * multiplier
            }
            let normRot = VRMQuaternion(eulerYXZ: rightYawDeg * degToRad, pitch: mappedPitchDeg * degToRad)
            let localRot = (rightEyeParentRestModelRotation.inverse * normRot * rightEyeRestModelRotation).normalized
            graph.localTransforms[rightIdx].rotation = localRot
            graph.updateWorldTransforms(from: rightIdx)
        }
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
