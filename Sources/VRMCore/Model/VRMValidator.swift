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
}

/// Validates a loaded `VRMDocument` for spec compliance (required humanoid bones,
/// node/material bounds, cyclic constraints, metadata completeness).
public enum VRMValidator {
    public static func validate(_ document: VRMDocument) -> VRMValidationReport {
        var issues: [VRMValidationIssue] = []

        // 1. Metadata checks
        if document.meta.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(VRMValidationIssue(
                severity: .warning,
                code: "META_EMPTY_NAME",
                message: "VRM metadata name is empty."
            ))
        }
        if document.meta.authors.isEmpty {
            issues.append(VRMValidationIssue(
                severity: .warning,
                code: "META_EMPTY_AUTHORS",
                message: "VRM metadata authors list is empty."
            ))
        }

        // 2. Required humanoid bones
        let missing = document.humanoid.missingRequiredBones()
        if !missing.isEmpty {
            issues.append(VRMValidationIssue(
                severity: .error,
                code: "HUMANOID_MISSING_REQUIRED_BONES",
                message: "Missing required humanoid bones: \(missing.map(\.rawValue).joined(separator: ", "))."
            ))
        }

        // 3. Humanoid bone node bounds
        let nodeCount = document.gltf.nodes.count
        for (bone, nodeIdx) in document.humanoid.humanBones {
            if nodeIdx < 0 || nodeIdx >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "HUMANOID_NODE_OUT_OF_BOUNDS",
                    message: "Humanoid bone '\(bone.rawValue)' references out-of-bounds node index \(nodeIdx)."
                ))
            }
        }

        // 4. Node constraint cycle check
        do {
            _ = try VRMNodeConstraintRuntime(constraints: document.nodeConstraints)
        } catch {
            issues.append(VRMValidationIssue(
                severity: .error,
                code: "NODE_CONSTRAINT_CYCLE",
                message: "Circular dependency detected in VRMC_node_constraint."
            ))
        }

        // 5. SpringBone node & collider group bounds
        for (sIdx, spring) in document.springBone.springs.enumerated() {
            for joint in spring.joints where joint.node < 0 || joint.node >= nodeCount {
                issues.append(VRMValidationIssue(
                    severity: .error,
                    code: "SPRINGBONE_JOINT_OUT_OF_BOUNDS",
                    message: "Spring \(sIdx) references out-of-bounds joint node \(joint.node)."
                ))
            }
            for cgIdx in spring.colliderGroups where cgIdx < 0 || cgIdx >= document.springBone.colliderGroups.count {
                issues.append(VRMValidationIssue(
                    severity: .warning,
                    code: "SPRINGBONE_COLLIDER_GROUP_OUT_OF_BOUNDS",
                    message: "Spring \(sIdx) references out-of-bounds collider group \(cgIdx)."
                ))
            }
        }

        return VRMValidationReport(issues: issues)
    }
}
