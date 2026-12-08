/// Parameters governing procedural foot stepping when explicit foot trackers are absent.
public struct VRIKLocomotionConfiguration: Sendable, Equatable {
    /// Enables procedural alternating foot stepping driven by body movement.
    public var isEnabled: Bool
    /// Distance threshold (meters) before initiating a new step.
    public var stepDistance: Float
    /// Forward/backward stride overshoot (meters) added in the travel direction.
    public var stepLength: Float
    /// Lateral stride overshoot (meters) when sidestepping.
    public var sideStepLength: Float
    /// Peak vertical foot lift (meters) at the midpoint of a step arc.
    public var stepHeight: Float
    /// Step playback speed (steps per second; `1.0 / stepSpeed` seconds per step).
    public var stepSpeed: Float
    /// Vertical offset (meters) added to ground height to align ankle/foot pivot.
    public var footYOffset: Float

    public init(
        isEnabled: Bool = true,
        stepDistance: Float = 0.22,
        stepLength: Float = 0.18,
        sideStepLength: Float = 0.10,
        stepHeight: Float = 0.12,
        stepSpeed: Float = 4.5,
        footYOffset: Float = 0.08
    ) {
        self.isEnabled = isEnabled
        self.stepDistance = stepDistance
        self.stepLength = stepLength
        self.sideStepLength = sideStepLength
        self.stepHeight = stepHeight
        self.stepSpeed = stepSpeed
        self.footYOffset = footYOffset
    }
}

/// Tuning parameters for full-body `VRIKSolver` evaluation.
public struct VRIKConfiguration: Sendable, Equatable {
    /// Optional override for the vector from `head` to `hips` in rest pose.
    /// When `nil`, `VRIKSolver` derives the offset automatically from the avatar's rest pose.
    public var headBodyPositionOffset: SIMD3<Float>?
    /// Responsiveness (`0...1`) for body yaw smoothing toward the head orientation.
    public var turnSmoothness: Float
    /// Fraction (`0...1`) of head pitch/roll distributed down the spine chain (`spine`/`chest`/`upperChest`/`neck`).
    public var spineRotationWeight: Float
    /// Fraction (`0...1`) by which `leftShoulder` / `rightShoulder` lean toward the hand target.
    public var shoulderFollowWeight: Float
    /// Default elbow pole offset relative to the shoulder in body-aligned space when `target.polePosition` is `nil`.
    public var leftElbowPoleOffset: SIMD3<Float>
    /// Default elbow pole offset relative to the shoulder in body-aligned space when `target.polePosition` is `nil`.
    public var rightElbowPoleOffset: SIMD3<Float>
    /// Default knee pole offset relative to the upper leg in body-aligned space when `target.polePosition` is `nil`.
    public var leftKneePoleOffset: SIMD3<Float>
    /// Default knee pole offset relative to the upper leg in body-aligned space when `target.polePosition` is `nil`.
    public var rightKneePoleOffset: SIMD3<Float>
    /// Minimum hips height (meters) above `floorY` to avoid collapsing through the floor.
    public var minHipsHeight: Float
    /// Procedural foot locomotion parameters used when foot targets are not provided.
    public var locomotion: VRIKLocomotionConfiguration

    public init(
        headBodyPositionOffset: SIMD3<Float>? = nil,
        turnSmoothness: Float = 0.15,
        spineRotationWeight: Float = 0.45,
        shoulderFollowWeight: Float = 0.25,
        leftElbowPoleOffset: SIMD3<Float> = SIMD3<Float>(-0.35, -0.25, -0.45),
        rightElbowPoleOffset: SIMD3<Float> = SIMD3<Float>(0.35, -0.25, -0.45),
        leftKneePoleOffset: SIMD3<Float> = SIMD3<Float>(-0.08, 0.0, 0.55),
        rightKneePoleOffset: SIMD3<Float> = SIMD3<Float>(0.08, 0.0, 0.55),
        minHipsHeight: Float = 0.35,
        locomotion: VRIKLocomotionConfiguration = VRIKLocomotionConfiguration()
    ) {
        self.headBodyPositionOffset = headBodyPositionOffset
        self.turnSmoothness = turnSmoothness
        self.spineRotationWeight = spineRotationWeight
        self.shoulderFollowWeight = shoulderFollowWeight
        self.leftElbowPoleOffset = leftElbowPoleOffset
        self.rightElbowPoleOffset = rightElbowPoleOffset
        self.leftKneePoleOffset = leftKneePoleOffset
        self.rightKneePoleOffset = rightKneePoleOffset
        self.minHipsHeight = minHipsHeight
        self.locomotion = locomotion
    }
}
