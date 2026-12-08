/// Standard humanoid joints driven by `VRIKSolver`.
public enum VRIKJoint: String, CaseIterable, Hashable, Sendable {
    case hips
    case spine
    case chest
    case upperChest
    case neck
    case head

    case leftShoulder
    case leftUpperArm
    case leftLowerArm
    case leftHand

    case rightShoulder
    case rightUpperArm
    case rightLowerArm
    case rightHand

    case leftUpperLeg
    case leftLowerLeg
    case leftFoot

    case rightUpperLeg
    case rightLowerLeg
    case rightFoot
}
