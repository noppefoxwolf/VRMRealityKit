import Foundation

/// Pure-Swift hierarchical skeleton state used by `VRIKSolver` for forward kinematics
/// and model-to-local rotation conversion without depending on RealityKit.
public struct VRIKSkeletonPose: Sendable, Equatable {
    /// Rest-pose local transforms (indexed by node index).
    public let restTransforms: [VRIKTransform]
    /// Current local transforms (modified in place by `VRIKSolver`).
    public var localTransforms: [VRIKTransform]
    /// Parent node index for each node (`nil` for root nodes).
    public let parents: [Int?]
    /// Topologically sorted node indices (parents always precede children).
    public let topologicalOrder: [Int]
    /// Mapping from `VRIKJoint` to node index in this skeleton.
    public let jointIndices: [VRIKJoint: Int]

    /// Cached model-space transforms computed from `localTransforms`.
    public private(set) var modelTransforms: [VRIKTransform]
    /// Cached model-space transforms of `restTransforms`.
    public let restModelTransforms: [VRIKTransform]

    public init(
        restTransforms: [VRIKTransform],
        parents: [Int?],
        jointIndices: [VRIKJoint: Int]
    ) {
        self.restTransforms = restTransforms
        self.localTransforms = restTransforms
        self.parents = parents
        self.jointIndices = jointIndices
        let order = Self.computeTopologicalOrder(count: restTransforms.count, parents: parents)
        self.topologicalOrder = order
        let restModels = Self.computeModelTransforms(
            localTransforms: restTransforms,
            parents: parents,
            order: order
        )
        self.restModelTransforms = restModels
        self.modelTransforms = restModels
    }

    public var nodeCount: Int { restTransforms.count }

    /// Resets `localTransforms` to `restTransforms` and recomputes forward kinematics.
    public mutating func resetToRestPose() {
        localTransforms = restTransforms
        modelTransforms = restModelTransforms
    }

    /// Recomputes `modelTransforms` from `localTransforms` in topological order.
    public mutating func updateForwardKinematics() {
        modelTransforms = Self.computeModelTransforms(
            localTransforms: localTransforms,
            parents: parents,
            order: topologicalOrder
        )
    }

    public func nodeIndex(for joint: VRIKJoint) -> Int? {
        guard let idx = jointIndices[joint], idx >= 0, idx < nodeCount else { return nil }
        return idx
    }

    public func modelPosition(of joint: VRIKJoint) -> SIMD3<Float>? {
        guard let idx = nodeIndex(for: joint) else { return nil }
        return modelTransforms[idx].translation
    }

    public func modelRotation(of joint: VRIKJoint) -> VRIKQuaternion? {
        guard let idx = nodeIndex(for: joint) else { return nil }
        return modelTransforms[idx].rotation
    }

    public func restModelPosition(of joint: VRIKJoint) -> SIMD3<Float>? {
        guard let idx = nodeIndex(for: joint) else { return nil }
        return restModelTransforms[idx].translation
    }

    public func restModelRotation(of joint: VRIKJoint) -> VRIKQuaternion? {
        guard let idx = nodeIndex(for: joint) else { return nil }
        return restModelTransforms[idx].rotation
    }

    /// Applies a model-space delta rotation to `joint` and updates its local rotation.
    /// Call `updateForwardKinematics()` when downstream joints need updated model transforms.
    public mutating func applyModelDeltaRotation(_ delta: VRIKQuaternion, to joint: VRIKJoint) {
        guard let idx = nodeIndex(for: joint) else { return }
        let parentModelRot = parentModelRotation(ofNode: idx)
        let currentModelRot = modelTransforms[idx].rotation
        let targetModelRot = (delta * currentModelRot).normalized
        localTransforms[idx].rotation = (parentModelRot.inverse * targetModelRot).normalized
    }

    /// Sets a joint's model-space rotation directly (preserving rest-pose bone-axis offset via `restDelta`).
    public mutating func setModelRotation(_ targetModelRotation: VRIKQuaternion, for joint: VRIKJoint) {
        guard let idx = nodeIndex(for: joint) else { return }
        let parentModelRot = parentModelRotation(ofNode: idx)
        localTransforms[idx].rotation = (parentModelRot.inverse * targetModelRotation).normalized
    }

    /// Moves a joint so its model-space translation equals `targetModelPosition`.
    public mutating func setModelPosition(_ targetModelPosition: SIMD3<Float>, for joint: VRIKJoint) {
        guard let idx = nodeIndex(for: joint) else { return }
        if let parentIdx = parents[idx], parentIdx >= 0, parentIdx < nodeCount {
            let parentModel = modelTransforms[parentIdx]
            let diff = targetModelPosition - parentModel.translation
            let unrotated = parentModel.rotation.inverse.act(diff)
            let sx = abs(parentModel.scale.x) > 1e-6 ? parentModel.scale.x : 1.0
            let sy = abs(parentModel.scale.y) > 1e-6 ? parentModel.scale.y : 1.0
            let sz = abs(parentModel.scale.z) > 1e-6 ? parentModel.scale.z : 1.0
            localTransforms[idx].translation = SIMD3<Float>(unrotated.x / sx, unrotated.y / sy, unrotated.z / sz)
        } else {
            localTransforms[idx].translation = targetModelPosition
        }
    }

    private func parentModelRotation(ofNode idx: Int) -> VRIKQuaternion {
        if let parentIdx = parents[idx], parentIdx >= 0, parentIdx < nodeCount {
            return modelTransforms[parentIdx].rotation
        }
        return .identity
    }

    private static func computeTopologicalOrder(count: Int, parents: [Int?]) -> [Int] {
        var visited = [Bool](repeating: false, count: count)
        var visiting = [Bool](repeating: false, count: count)
        var order: [Int] = []
        order.reserveCapacity(count)

        func visit(_ i: Int) {
            guard i >= 0, i < count, !visited[i], !visiting[i] else { return }
            visiting[i] = true
            if let p = parents[i], p >= 0, p < count, p != i {
                visit(p)
            }
            visiting[i] = false
            visited[i] = true
            order.append(i)
        }

        for i in 0..<count {
            visit(i)
        }
        return order
    }

    private static func computeModelTransforms(
        localTransforms: [VRIKTransform],
        parents: [Int?],
        order: [Int]
    ) -> [VRIKTransform] {
        var models = [VRIKTransform](repeating: .identity, count: localTransforms.count)
        for i in order {
            if let p = parents[i], p >= 0, p < localTransforms.count, p != i {
                models[i] = models[p].composed(with: localTransforms[i])
            } else {
                models[i] = localTransforms[i]
            }
        }
        return models
    }
}

/// Heuristic bone-name matcher supporting VRM (`J_Bip_*`), Mixamo (`mixamorig:*`),
/// Unity Humanoid, Blender (`*.L`/`*.R`), and ARKit naming conventions.
public enum VRIKJointMatcher {
    /// Matches a list of bone/entity names to `VRIKJoint` indices.
    public static func match(jointNames: [String]) -> [VRIKJoint: Int] {
        var result: [VRIKJoint: Int] = [:]
        for (index, rawName) in jointNames.enumerated() {
            guard let joint = classify(rawName), result[joint] == nil else { continue }
            result[joint] = index
        }
        return result
    }

    /// Classifies a single bone name into a `VRIKJoint`, or `nil` if unrecognized.
    public static func classify(_ rawName: String) -> VRIKJoint? {
        // Strip namespace/armature prefixes like "mixamorig:", "Armature/", "J_Bip_C_"
        let baseName = rawName.split(separator: "/").last.map(String.init) ?? rawName
        let stripped = baseName.split(separator: ":").last.map(String.init) ?? baseName
        let lower = stripped.lowercased()

        // Detect side (left / right) from tokens or suffixes.
        let side = detectSide(lower)

        // Normalize to alphanumeric tokens for resilient matching.
        let compact = lower
            .replacingOccurrences(of: "j_bip_c_", with: "")
            .replacingOccurrences(of: "j_bip_l_", with: "")
            .replacingOccurrences(of: "j_bip_r_", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: " ", with: "")

        // Reject common non-humanoid/auxiliary bones (eyes, fingers, hair, skirts, end-sites)
        if compact.contains("eye") || compact.contains("hair") || compact.contains("skirt")
            || compact.contains("bust") || compact.contains("breast")
            || compact.contains("thumb") || compact.contains("index")
            || compact.contains("middle") || compact.contains("ring") || compact.contains("little")
            || compact.contains("pinky") || compact.contains("toe") || compact.contains("twist")
            || compact.contains("end") || compact.contains("sec")
        {
            return nil
        }

        // Axial joints (center)
        if side == nil {
            if compact == "hips" || compact == "pelvis" || compact == "hip" {
                return .hips
            }
            if compact == "upperchest" || compact == "spine2" || compact == "chest1" {
                return .upperChest
            }
            if compact == "chest" || compact == "spine1" {
                return .chest
            }
            if compact == "spine" || compact == "spine0" {
                return .spine
            }
            if compact == "neck" || compact == "neck1" {
                return .neck
            }
            if compact == "head" {
                return .head
            }
        }

        guard let side else { return nil }

        // Remove side markers to inspect the anatomical part name.
        let core = stripSideTokens(from: compact)

        // Shoulders & Arms
        if core == "shoulder" || core == "clavicle" || core == "collar" {
            return side == .left ? .leftShoulder : .rightShoulder
        }
        if core == "upperarm" || core == "arm" || core == "uparm" {
            return side == .left ? .leftUpperArm : .rightUpperArm
        }
        if core == "lowerarm" || core == "forearm" || core == "elbow" {
            return side == .left ? .leftLowerArm : .rightLowerArm
        }
        if core == "hand" || core == "wrist" {
            return side == .left ? .leftHand : .rightHand
        }

        // Legs & Feet
        if core == "upperleg" || core == "upleg" || core == "thigh" {
            return side == .left ? .leftUpperLeg : .rightUpperLeg
        }
        if core == "lowerleg" || core == "leg" || core == "shin" || core == "calf" || core == "knee" {
            return side == .left ? .leftLowerLeg : .rightLowerLeg
        }
        if core == "foot" || core == "ankle" {
            return side == .left ? .leftFoot : .rightFoot
        }

        return nil
    }

    private enum Side {
        case left
        case right
    }

    private static func detectSide(_ lower: String) -> Side? {
        if lower.contains("left") || lower.hasPrefix("j_bip_l_") || lower.hasPrefix("l_")
            || lower.hasSuffix("_l") || lower.hasSuffix(".l") || lower.hasSuffix("-l")
            || lower.contains("_l_")
        {
            return .left
        }
        if lower.contains("right") || lower.hasPrefix("j_bip_r_") || lower.hasPrefix("r_")
            || lower.hasSuffix("_r") || lower.hasSuffix(".r") || lower.hasSuffix("-r")
            || lower.contains("_r_")
        {
            return .right
        }
        return nil
    }

    private static func stripSideTokens(from compact: String) -> String {
        var s = compact
            .replacingOccurrences(of: "left", with: "")
            .replacingOccurrences(of: "right", with: "")
        if s.hasPrefix("l") && s.count > 3 && !s.hasPrefix("leg") && !s.hasPrefix("lower") {
            s.removeFirst()
        } else if s.hasPrefix("r") && s.count > 3 {
            s.removeFirst()
        }
        if s.hasSuffix("l") && s.count > 3 && !s.hasSuffix("collar") {
            s.removeLast()
        } else if s.hasSuffix("r") && s.count > 3 && !s.hasSuffix("shoulder") && !s.hasSuffix("collar") {
            s.removeLast()
        }
        return s
    }
}
