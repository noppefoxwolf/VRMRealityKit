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
    /// Optional explicit vertical offset (meters) above `floorY` for the ankle/foot pivot.
    /// When `nil`, `VRIKSolver` derives the offset automatically from the avatar's rest foot height.
    public var footYOffset: Float?

    public init(
        isEnabled: Bool = true,
        stepDistance: Float = 0.22,
        stepLength: Float = 0.16,
        sideStepLength: Float = 0.09,
        stepHeight: Float = 0.10,
        stepSpeed: Float = 4.5,
        footYOffset: Float? = nil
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
///
/// Default pole offsets follow right-handed VRM 1.0 / RealityKit avatar convention
/// (`+Y` up, `+Z` forward, avatar's **left** along `+X`, avatar's **right** along `-X`).
public struct VRIKConfiguration: Sendable, Equatable {
    /// Optional override for the vector from `head` to `hips` in rest pose.
    /// When `nil`, `VRIKSolver` derives the offset automatically from the avatar's rest pose.
    public var headBodyPositionOffset: SIMD3<Float>?
    /// Responsiveness (`0...1`) for body yaw smoothing toward the head orientation.
    public var turnSmoothness: Float
    /// Fraction (`0...1`) of head pitch/roll/yaw distributed down the spine chain (`spine`/`chest`/`upperChest`/`neck`).
    public var spineRotationWeight: Float
    /// Fraction (`0...1`) by which `leftShoulder` / `rightShoulder` lean toward the hand target.
    public var shoulderFollowWeight: Float
    /// Maximum shoulder rotation angle (radians) to prevent unnatural shrugging or clipping.
    public var maxShoulderAngle: Float
    /// Fraction (`0...1`) of wrist roll distributed along the forearm axis to prevent candy-wrapper wrist twisting.
    public var forearmTwistWeight: Float
    /// Soft extension margin (`0...0.08`) that smoothly eases limb extension near full reach to prevent IK popping.
    public var softReachMargin: Float
    /// Default elbow pole offset relative to the left shoulder in body-aligned space (`+X` is avatar's left).
    public var leftElbowPoleOffset: SIMD3<Float>
    /// Default elbow pole offset relative to the right shoulder in body-aligned space (`-X` is avatar's right).
    public var rightElbowPoleOffset: SIMD3<Float>
    /// Default knee pole offset relative to the left upper leg in body-aligned space (`+Z` forward, `+X` left).
    public var leftKneePoleOffset: SIMD3<Float>
    /// Default knee pole offset relative to the right upper leg in body-aligned space (`+Z` forward, `-X` right).
    public var rightKneePoleOffset: SIMD3<Float>
    /// Minimum hips height (meters) above `floorY` to avoid collapsing through the floor.
    public var minHipsHeight: Float
    /// Procedural foot locomotion parameters used when foot targets are not provided.
    public var locomotion: VRIKLocomotionConfiguration

    public init(
        headBodyPositionOffset: SIMD3<Float>? = nil,
        turnSmoothness: Float = 0.15,
        spineRotationWeight: Float = 0.45,
        shoulderFollowWeight: Float = 0.22,
        maxShoulderAngle: Float = 0.35,
        forearmTwistWeight: Float = 0.45,
        softReachMargin: Float = 0.02,
        leftElbowPoleOffset: SIMD3<Float> = SIMD3<Float>(0.35, -0.25, -0.45),
        rightElbowPoleOffset: SIMD3<Float> = SIMD3<Float>(-0.35, -0.25, -0.45),
        leftKneePoleOffset: SIMD3<Float> = SIMD3<Float>(0.08, 0.0, 0.55),
        rightKneePoleOffset: SIMD3<Float> = SIMD3<Float>(-0.08, 0.0, 0.55),
        minHipsHeight: Float = 0.35,
        locomotion: VRIKLocomotionConfiguration = VRIKLocomotionConfiguration()
    ) {
        self.headBodyPositionOffset = headBodyPositionOffset
        self.turnSmoothness = turnSmoothness
        self.spineRotationWeight = spineRotationWeight
        self.shoulderFollowWeight = shoulderFollowWeight
        self.maxShoulderAngle = maxShoulderAngle
        self.forearmTwistWeight = forearmTwistWeight
        self.softReachMargin = softReachMargin
        self.leftElbowPoleOffset = leftElbowPoleOffset
        self.rightElbowPoleOffset = rightElbowPoleOffset
        self.leftKneePoleOffset = leftKneePoleOffset
        self.rightKneePoleOffset = rightKneePoleOffset
        self.minHipsHeight = minHipsHeight
        self.locomotion = locomotion
    }
}
