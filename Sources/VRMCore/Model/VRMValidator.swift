import Foundation
import VRMGLTF

/// Severity level for a `VRMValidationIssue`.
public enum VRMValidationSeverity: String, Sendable, Equatable {
    case warning
    case error
}

/// Single diagnostic issue reported by `VRMValidator`.
public struct VRMValidationIssue: Sendable, Equatable {
    public let severity: VRMValidationSeverity
    public let code: String
    public let message: String

    public init(severity: VRMValidationSeverity, code: String, message: String) {
        self.severity = severity
        self.code = code
        self.message = message
    }
}

/// Result of validating a `VRMDocument` against the VRM 1.0 specification.
public struct VRMValidationReport: Sendable, Equatable {
    public let issues: [VRMValidationIssue]

    public var isValid: Bool {
        !issues.contains { $0.severity == .error }
    }

    public var errors: [VRMValidationIssue] {
        issues.filter { $0.severity == .error }
    }

    public var warnings: [VRMValidationIssue] {
        issues.filter { $0.severity == .warning }
    }

    public init(issues: [VRMValidationIssue]) {
        self.issues = issues
    }
}

/// Validates a loaded `VRMDocument` for VRM 1.0 specification compliance
/// (metadata, humanoid topology/uniqueness/scale, expressions, firstPerson,
/// node constraints, and SpringBone chains/colliders).
public enum VRMValidator {
    public static func validate(_ document: VRMDocument) -> VRMValidationReport {
        var issues: [VRMValidationIssue] = []
        let nodes = document.gltf.nodes
        let nodeCount = nodes.count
        let materialCount = document.gltf.materials.count

        // Build glTF parent lookup for ancestry & scale checks
        var nodeParent = [Int?](repeating: nil, count: nodeCount)
        for (parentIdx, node) in nodes.enumerated() {
            for childIdx in node.children where childIdx >= 0 && childIdx < nodeCount {
                nodeParent[childIdx] = parentIdx
            }
        }

        // 1. Metadata checks
        validateMeta(document, issues: &issues)

        // 2. Humanoid checks (required bones, bounds, uniqueness, dependent optional parents, hierarchy, positive scale)
        validateHumanoid(document, nodes: nodes, nodeParent: nodeParent, issues: &issues)

        // 3. Expression checks (morph target node/index bounds, material bounds)
        validateExpressions(document, nodes: nodes, materialCount: materialCount, issues: &issues)

        // 4. FirstPerson checks
        validateFirstPerson(document, nodes: nodes, issues: &issues)

        // 5. NodeConstraint checks (bounds, self-reference, cycles)
        validateNodeConstraints(document, nodeCount: nodeCount, issues: &issues)

        // 6. SpringBone checks (joints.count >= 2, bounds, duplicate joints, center, colliders, colliderGroups)
        validateSpringBone(document, nodeCount: nodeCount, issues: &issues)

        return VRMValidationReport(issues: issues)
    }

    // MARK: - 1. Meta

    private static func validateMeta(_ document: VRMDocument, issues: inout [VRMValidationIssue]) {
        if document.meta.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(VRMValidationIssue(
                severity: .warning,
                code: "META_EMPTY_NAME",
                message: "VRM metadata name is empty."
            ))
        }
        let nonEmptyAuthors = document.meta.authors.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if nonEmptyAuthors.isEmpty {
            issues.append(VRMValidationIssue(
                severity: .warning,
                code: "META_EMPTY_AUTHORS",
                message: "VRM metadata authors list is empty."
            ))
        }
        if let license = document.meta.licenseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !license.isEmpty {
            // valid
        } else {
            issues.append(VRMValidationIssue(
                severity: .warning,
                code: "META_MISSING_LICENSE_URL",
                message: "VRM metadata licenseURL is missing."
            ))
        }
        if let thumbIdx = document.meta.thumbnailImageIndex {
            if thumbIdx < 0 || thumbIdx >= document.gltf.images.count {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "META_THUMBNAIL_OUT_OF_BOUNDS",
                    message: "VRM metadata thumbnailImage index \(thumbIdx) is out of bounds (images count: \(document.gltf.images.count))."
                ))
            }
        }
    }

    // MARK: - 2. Humanoid

    private static func validateHumanoid(
        _ document: VRMDocument,
        nodes: [GLTFNode],
        nodeParent: [Int?],
        issues: inout [VRMValidationIssue]
    ) {
        let nodeCount = nodes.count
        let humanBones = document.humanoid.humanBones

        let missing = document.humanoid.missingRequiredBones()
        if !missing.isEmpty {
            issues.append(VRMValidationIssue(
                severity: .error,
                code: "HUMANOID_MISSING_REQUIRED_BONES",
                message: "Missing required humanoid bones: \(missing.map(\.rawValue).joined(separator: ", "))."
            ))
        }

        let sortedBones = humanBones.keys.sorted { $0.rawValue < $1.rawValue }
        var nodeToBone: [Int: VRMHumanoidBone] = [:]

        for bone in sortedBones {
            guard let nodeIdx = humanBones[bone] else { continue }
            if nodeIdx < 0 || nodeIdx >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "HUMANOID_NODE_OUT_OF_BOUNDS",
                    message: "Humanoid bone '\(bone.rawValue)' references out-of-bounds node index \(nodeIdx)."
                ))
                continue
            }

            // Uniqueness: no two humanoid bones may share the same glTF node
            if let existing = nodeToBone[nodeIdx] {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "HUMANOID_DUPLICATE_NODE",
                    message: "Humanoid bones '\(existing.rawValue)' and '\(bone.rawValue)' reference the same node index \(nodeIdx)."
                ))
            } else {
                nodeToBone[nodeIdx] = bone
            }

            // Dependent optional parent bones (e.g. upperChest requires chest, distal finger requires intermediate)
            if let requiredParent = bone.requiredOptionalParentBone, humanBones[requiredParent] == nil {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "HUMANOID_DEPENDENT_BONE_MISSING_PARENT",
                    message: "Optional humanoid bone '\(bone.rawValue)' requires parent bone '\(requiredParent.rawValue)' to be assigned."
                ))
            }

            // Parent-child ancestry check against nearest assigned ancestor bone
            var ancestorBone = bone.parentBone
            while let candidate = ancestorBone {
                if let ancestorNodeIdx = humanBones[candidate] {
                    if ancestorNodeIdx >= 0, ancestorNodeIdx < nodeCount,
                       !isStrictDescendant(nodeIdx, of: ancestorNodeIdx, nodeParent: nodeParent) {
                        issues.append(VRMValidationIssue(
                            severity: .error,
                            code: "HUMANOID_INVALID_HIERARCHY",
                            message: "Humanoid bone '\(bone.rawValue)' (node \(nodeIdx)) must be a descendant of '\(candidate.rawValue)' (node \(ancestorNodeIdx))."
                        ))
                    }
                    break
                }
                ancestorBone = candidate.parentBone
            }

            // Positive scale check on humanoid bone node
            if !hasPositiveScale(nodes[nodeIdx]) {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "HUMANOID_NON_POSITIVE_SCALE",
                    message: "Humanoid bone '\(bone.rawValue)' (node \(nodeIdx)) has non-positive scale."
                ))
            }
        }
    }

    private static func isStrictDescendant(_ node: Int, of ancestor: Int, nodeParent: [Int?]) -> Bool {
        guard node != ancestor else { return false }
        var current = nodeParent[node]
        var visited = Set<Int>([node])
        while let parent = current {
            if parent == ancestor { return true }
            if !visited.insert(parent).inserted { break }
            current = nodeParent[parent]
        }
        return false
    }

    private static func hasPositiveScale(_ node: GLTFNode) -> Bool {
        if let scale = node.scale, scale.count >= 3 {
            return scale[0] > 0 && scale[1] > 0 && scale[2] > 0
        }
        if let mat = node.matrix, mat.count == 16 {
            let transform = VRMMatrix4x4(columnMajor: mat).decomposedTransform()
            return transform.scale.x > 0 && transform.scale.y > 0 && transform.scale.z > 0
        }
        return true
    }

    // MARK: - 3. Expressions

    private static func validateExpressions(
        _ document: VRMDocument,
        nodes: [GLTFNode],
        materialCount: Int,
        issues: inout [VRMValidationIssue]
    ) {
        let nodeCount = nodes.count
        let meshes = document.gltf.meshes

        for (key, expr) in document.expressions.sorted(by: { $0.key.name < $1.key.name }) {
            for bind in expr.morphTargetBinds {
                if bind.node < 0 || bind.node >= nodeCount {
                    issues.append(VRMValidationIssue(
                        severity: .error,
                        code: "EXPRESSION_MORPH_NODE_OUT_OF_BOUNDS",
                        message: "Expression '\(key.name)' morphTargetBind references out-of-bounds node \(bind.node)."
                    ))
                    continue
                }
                guard let meshIdx = nodes[bind.node].mesh, meshIdx >= 0, meshIdx < meshes.count else {
                    issues.append(VRMValidationIssue(
                        severity: .error,
                        code: "EXPRESSION_MORPH_NODE_OUT_OF_BOUNDS",
                        message: "Expression '\(key.name)' morphTargetBind references node \(bind.node) which has no valid mesh."
                    ))
                    continue
                }
                let maxTargets = meshes[meshIdx].primitives.map(\.targets.count).max() ?? 0
                if bind.index < 0 || bind.index >= maxTargets {
                    issues.append(VRMValidationIssue(
                        severity: .error,
                        code: "EXPRESSION_MORPH_INDEX_OUT_OF_BOUNDS",
                        message: "Expression '\(key.name)' morphTargetBind index \(bind.index) is out of bounds for node \(bind.node) (targets: \(maxTargets))."
                    ))
                }
            }

            for bind in expr.materialColorBinds {
                if bind.material < 0 || bind.material >= materialCount {
                    issues.append(VRMValidationIssue(
                        severity: .error,
                        code: "EXPRESSION_MATERIAL_OUT_OF_BOUNDS",
                        message: "Expression '\(key.name)' materialColorBind references out-of-bounds material \(bind.material)."
                    ))
                }
            }

            for bind in expr.textureTransformBinds {
                if bind.material < 0 || bind.material >= materialCount {
                    issues.append(VRMValidationIssue(
                        severity: .error,
                        code: "EXPRESSION_MATERIAL_OUT_OF_BOUNDS",
                        message: "Expression '\(key.name)' textureTransformBind references out-of-bounds material \(bind.material)."
                    ))
                }
            }
        }
    }

    // MARK: - 4. FirstPerson

    private static func validateFirstPerson(
        _ document: VRMDocument,
        nodes: [GLTFNode],
        issues: inout [VRMValidationIssue]
    ) {
        let nodeCount = nodes.count
        for annotation in document.firstPerson.meshAnnotations {
            if annotation.node < 0 || annotation.node >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "FIRST_PERSON_NODE_OUT_OF_BOUNDS",
                    message: "FirstPerson meshAnnotation references out-of-bounds node \(annotation.node)."
                ))
            } else if nodes[annotation.node].mesh == nil {
                issues.append(VRMValidationIssue(
                    severity: .warning,
                    code: "FIRST_PERSON_NODE_MISSING_MESH",
                    message: "FirstPerson meshAnnotation references node \(annotation.node) which has no mesh."
                ))
            }
        }
    }

    // MARK: - 5. Node Constraints

    private static func validateNodeConstraints(
        _ document: VRMDocument,
        nodeCount: Int,
        issues: inout [VRMValidationIssue]
    ) {
        for constraint in document.nodeConstraints {
            let dst = constraint.destinationNode
            let src = constraint.kind.sourceNode
            if dst < 0 || dst >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "NODE_CONSTRAINT_NODE_OUT_OF_BOUNDS",
                    message: "Node constraint references out-of-bounds destination node \(dst)."
                ))
            }
            if src < 0 || src >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "NODE_CONSTRAINT_NODE_OUT_OF_BOUNDS",
                    message: "Node constraint on node \(dst) references out-of-bounds source node \(src)."
                ))
            }
            if dst == src {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "NODE_CONSTRAINT_SELF_REFERENCE",
                    message: "Node constraint on node \(dst) cannot reference itself as source."
                ))
            }
        }

        do {
            _ = try VRMNodeConstraintRuntime(constraints: document.nodeConstraints)
        } catch {
            issues.append(VRMValidationIssue(
                severity: .error,
                code: "NODE_CONSTRAINT_CYCLE",
                message: "Circular dependency detected in VRMC_node_constraint."
            ))
        }
    }

    // MARK: - 6. SpringBone

    private static func validateSpringBone(
        _ document: VRMDocument,
        nodeCount: Int,
        issues: inout [VRMValidationIssue]
    ) {
        let sb = document.springBone

        for (cIdx, collider) in sb.colliders.enumerated() {
            if collider.node < 0 || collider.node >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "SPRINGBONE_COLLIDER_NODE_OUT_OF_BOUNDS",
                    message: "SpringBone collider \(cIdx) references out-of-bounds node \(collider.node)."
                ))
            }
        }

        for (gIdx, group) in sb.colliderGroups.enumerated() {
            for cIdx in group.colliders where cIdx < 0 || cIdx >= sb.colliders.count {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "SPRINGBONE_COLLIDER_OUT_OF_BOUNDS",
                    message: "SpringBone collider group \(gIdx) references out-of-bounds collider \(cIdx)."
                ))
            }
        }

        var seenJointNodes = Set<Int>()
        for (sIdx, spring) in sb.springs.enumerated() {
            if spring.joints.count < 2 {
                issues.append(VRMValidationIssue(
                    severity: document.version.isVRM0 ? .warning : .error,
                    code: "SPRINGBONE_INSUFFICIENT_JOINTS",
                    message: "Spring \(sIdx) has fewer than 2 joints (\(spring.joints.count))."
                ))
            }

            if let center = spring.center, center < 0 || center >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "SPRINGBONE_CENTER_OUT_OF_BOUNDS",
                    message: "Spring \(sIdx) references out-of-bounds center node \(center)."
                ))
            }

            for joint in spring.joints {
                if joint.node < 0 || joint.node >= nodeCount {
                    issues.append(VRMValidationIssue(
                        severity: .error,
                        code: "SPRINGBONE_JOINT_OUT_OF_BOUNDS",
                        message: "Spring \(sIdx) references out-of-bounds joint node \(joint.node)."
                    ))
                    continue
                }
                if !seenJointNodes.insert(joint.node).inserted {
                    issues.append(VRMValidationIssue(
                        severity: .error,
                        code: "SPRINGBONE_DUPLICATE_JOINT",
                        message: "Spring \(sIdx) duplicates joint node \(joint.node)."
                    ))
                }
            }

            for cgIdx in spring.colliderGroups where cgIdx < 0 || cgIdx >= sb.colliderGroups.count {
                issues.append(VRMValidationIssue(
                    severity: .warning,
                    code: "SPRINGBONE_COLLIDER_GROUP_OUT_OF_BOUNDS",
                    message: "Spring \(sIdx) references out-of-bounds collider group \(cgIdx)."
                ))
            }
        }
    }
}
