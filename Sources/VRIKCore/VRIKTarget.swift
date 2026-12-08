/// A single IK effector target expressed in the avatar's root (model) space.
public struct VRIKTarget: Sendable, Equatable {
    /// Target position in avatar root space.
    public var position: SIMD3<Float>
    /// Optional target orientation in avatar root space.
    public var rotation: VRIKQuaternion?
    /// Position blend weight in `0...1`.
    public var positionWeight: Float
    /// Rotation blend weight in `0...1`.
    public var rotationWeight: Float
    /// Optional pole hint (e.g. elbow or knee direction) in avatar root space.
    public var polePosition: SIMD3<Float>?
    /// Local-space position offset applied relative to the tracked orientation (analogous to VR rig target offsets).
    public var trackingPositionOffset: SIMD3<Float>
    /// Local-space rotation offset applied on top of `rotation`.
    public var trackingRotationOffset: VRIKQuaternion

    public init(
        position: SIMD3<Float>,
        rotation: VRIKQuaternion? = nil,
        positionWeight: Float = 1.0,
        rotationWeight: Float = 1.0,
        polePosition: SIMD3<Float>? = nil,
        trackingPositionOffset: SIMD3<Float> = .zero,
        trackingRotationOffset: VRIKQuaternion = .identity
    ) {
        self.position = position
        self.rotation = rotation
        self.positionWeight = positionWeight
        self.rotationWeight = rotationWeight
        self.polePosition = polePosition
        self.trackingPositionOffset = trackingPositionOffset
        self.trackingRotationOffset = trackingRotationOffset
    }

    /// Position after applying `trackingPositionOffset` in the target's orientation frame.
    public var resolvedPosition: SIMD3<Float> {
        guard vrikLengthSquared(trackingPositionOffset) > 1e-12 else { return position }
        if let rotation {
            return position + rotation.normalized.act(trackingPositionOffset)
        }
        return position + trackingPositionOffset
    }

    /// Orientation after applying `trackingRotationOffset`.
    public var resolvedRotation: VRIKQuaternion? {
        guard let rotation else { return nil }
        return (rotation * trackingRotationOffset).normalized
    }
}

/// Collection of VR tracking targets in the avatar's root (model) space.
public struct VRIKTargets: Sendable, Equatable {
    public var head: VRIKTarget?
    public var leftHand: VRIKTarget?
    public var rightHand: VRIKTarget?
    public var pelvis: VRIKTarget?
    public var leftFoot: VRIKTarget?
    public var rightFoot: VRIKTarget?

    public init(
        head: VRIKTarget? = nil,
        leftHand: VRIKTarget? = nil,
        rightHand: VRIKTarget? = nil,
        pelvis: VRIKTarget? = nil,
        leftFoot: VRIKTarget? = nil,
        rightFoot: VRIKTarget? = nil
    ) {
        self.head = head
        self.leftHand = leftHand
        self.rightHand = rightHand
        self.pelvis = pelvis
        self.leftFoot = leftFoot
        self.rightFoot = rightFoot
    }
}
