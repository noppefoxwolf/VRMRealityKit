import Foundation

/// All 55 standard humanoid bones defined by the VRM 1.0 specification.
public enum VRMHumanoidBone: String, CaseIterable, Sendable, Equatable, Hashable, Codable {
    // Torso
    case hips
    case spine
    case chest
    case upperChest
    case neck
    case head

    // Head details
    case leftEye
    case rightEye
    case jaw

    // Left Arm
    case leftShoulder
    case leftUpperArm
    case leftLowerArm
    case leftHand

    // Right Arm
    case rightShoulder
    case rightUpperArm
    case rightLowerArm
    case rightHand

    // Left Leg
    case leftUpperLeg
    case leftLowerLeg
    case leftFoot
    case leftToes

    // Right Leg
    case rightUpperLeg
    case rightLowerLeg
    case rightFoot
    case rightToes

    // Left Hand Fingers
    case leftThumbMetacarpal
    case leftThumbProximal
    case leftThumbDistal
    case leftIndexProximal
    case leftIndexIntermediate
    case leftIndexDistal
    case leftMiddleProximal
    case leftMiddleIntermediate
    case leftMiddleDistal
    case leftRingProximal
    case leftRingIntermediate
    case leftRingDistal
    case leftLittleProximal
    case leftLittleIntermediate
    case leftLittleDistal

    // Right Hand Fingers
    case rightThumbMetacarpal
    case rightThumbProximal
    case rightThumbDistal
    case rightIndexProximal
    case rightIndexIntermediate
    case rightIndexDistal
    case rightMiddleProximal
    case rightMiddleIntermediate
    case rightMiddleDistal
    case rightRingProximal
    case rightRingIntermediate
    case rightRingDistal
    case rightLittleProximal
    case rightLittleIntermediate
    case rightLittleDistal

    /// The 15 required bones in the VRM 1.0 humanoid specification.
    public static let requiredBones: Set<VRMHumanoidBone> = [
        .hips, .spine, .head,
        .leftUpperLeg, .leftLowerLeg, .leftFoot,
        .rightUpperLeg, .rightLowerLeg, .rightFoot,
        .leftUpperArm, .leftLowerArm, .leftHand,
        .rightUpperArm, .rightLowerArm, .rightHand,
    ]

    public var isRequired: Bool {
        Self.requiredBones.contains(self)
    }

    /// Maps a VRM 1.0 humanoid bone name into the canonical `VRMHumanoidBone`.
    public init?(vrm1Name: String) {
        self.init(rawValue: vrm1Name)
    }

    /// Maps a VRM 0.x humanoid bone name into the canonical VRM 1.0 `VRMHumanoidBone`,
    /// translating VRM 0.x thumb names (`thumbProximal` -> `thumbMetacarpal`, `thumbIntermediate` -> `thumbProximal`).
    public init?(vrm0Name: String) {
        switch vrm0Name {
        case "leftThumbProximal": self = .leftThumbMetacarpal
        case "leftThumbIntermediate": self = .leftThumbProximal
        case "rightThumbProximal": self = .rightThumbMetacarpal
        case "rightThumbIntermediate": self = .rightThumbProximal
        default:
            self.init(rawValue: vrm0Name)
        }
    }

    /// Maps a VRM 1.0 humanoid bone name (with legacy fallback for `thumbIntermediate`).
    /// Prefer `init?(vrm1Name:)` or `init?(vrm0Name:)` when the source VRM version is known.
    public init?(vrmName: String) {
        if let exact = VRMHumanoidBone(rawValue: vrmName) {
            self = exact
            return
        }
        switch vrmName {
        case "leftThumbIntermediate": self = .leftThumbProximal
        case "rightThumbIntermediate": self = .rightThumbProximal
        default: return nil
        }
    }
}
