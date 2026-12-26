/// Parameters governing procedural foot stepping when explicit foot trackers are absent.
///
/// Default values are grounded in normal human gait biomechanics:
/// - Swing phase duration ~0.36 s (`stepSpeed = 2.8`, corresponding to ~40% swing phase at ~115 steps/min cadence).
/// - Natural swing foot lift height ~5.5 cm (`stepHeight = 0.055`, above ~2 cm minimum toe clearance without marching).
public struct VRIKLocomotionConfiguration: Sendable, Equatable {
    /// Enables procedural alternating foot stepping driven by body movement.
    public var isEnabled: Bool
    /// Planar drift threshold (meters) before initiating a corrective step.
    public var stepDistance: Float
    /// Forward/backward stride overshoot (meters) added in the travel direction.
    public var stepLength: Float
    /// Lateral stride overshoot (meters) when sidestepping.
    public var sideStepLength: Float
    /// Peak vertical foot lift (meters) at mid-swing (~0.055 m matches natural gait clearance).
    public var stepHeight: Float
    /// Step playback rate (1 / swing duration in seconds; `2.8` ~= 0.36 s swing phase).
    public var stepSpeed: Float
    /// Optional explicit vertical offset (meters) above `floorY` for the ankle/foot pivot.
    /// When `nil`, `VRIKSolver` derives the offset automatically from the avatar's rest foot height.
    public var footYOffset: Float?

    public init(
        isEnabled: Bool = true,
        stepDistance: Float = 0.24,
        stepLength: Float = 0.14,
        sideStepLength: Float = 0.08,
        stepHeight: Float = 0.055,
        stepSpeed: Float = 2.8,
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
///
/// Biomechanical defaults:
/// - **Scapulohumeral rhythm** (Inman et al.): initial 30° (`0.5236` rad) setting phase is driven by the
///   glenohumeral joint alone, followed by a 2:1 humeral-to-scapular ratio (`shoulderFollowWeight = 0.33`)
///   clamped to physiological clavicle elevation (`maxShoulderAngle = 25°`).
/// - **Head-trunk coordination**: trunk yaw remains stationary within a comfortable cervical rotation
///   deadzone (`headYawDeadzone = ±25°`) before smoothly turning to follow larger gaze shifts.
/// - **Cervical vs. thoracolumbar ROM** (AAOS normative values): neck carries the majority of axial/sagittal
///   head rotation while thoracolumbar segments are bounded (`spineRotationWeight = 0.35`, `maxSpineSegmentAngle = 20°`).
/// - **Forearm pronation/supination** (Kapandji): wrist radiocarpal joint is primarily 2-DOF; axial roll is
///   distributed 65% to the forearm (`forearmTwistWeight = 0.65`) to avoid wrist mesh torsion.
public struct VRIKConfiguration: Sendable, Equatable {
    /// Optional override for the vector from `head` to `hips` in rest pose.
    /// When `nil`, `VRIKSolver` derives the offset automatically from the avatar's rest pose.
    public var headBodyPositionOffset: SIMD3<Float>?
    /// Comfortable cervical yaw deadzone (radians, default `25°`) within which turning the head
    /// does not rotate the torso/hips.
    public var headYawDeadzone: Float
    /// Responsiveness (`0...1`) for body yaw smoothing once head yaw exceeds `headYawDeadzone`.
    public var turnSmoothness: Float
    /// Fraction (`0...1`) of head rotation distributed across the spine/neck chain (`0.35` reflects
    /// cervical mobility vs. rib-cage-constrained thoracic stiffness).
    public var spineRotationWeight: Float
    /// Maximum rotation angle (radians, default `20°`) applied to any individual spine/chest segment.
    public var maxSpineSegmentAngle: Float
    /// Scapulohumeral setting phase threshold (radians, default `30°`) below which the shoulder/clavicle
    /// stays neutral and only the upper arm moves.
    public var shoulderSettingPhaseAngle: Float
    /// Ratio (`0...1`) of humeral angle beyond `shoulderSettingPhaseAngle` contributed by the shoulder
    /// (`0.33` matches the 2:1 scapulohumeral rhythm).
    public var shoulderFollowWeight: Float
    /// Maximum shoulder/clavicle rotation angle (radians, default `25°`).
    public var maxShoulderAngle: Float
    /// Fraction (`0...1`) of wrist axial roll distributed along the forearm (`0.65` reflects radioulnar
    /// pronation/supination vs. 2-DOF radiocarpal wrist).
    public var forearmTwistWeight: Float
    /// Maximum physiological wrist flexion/extension/deviation angle (radians, default `60°`) relative
    /// to the forearm axis, preventing unnatural wrist folding under extreme tracker orientations.
    public var maxWristSwingAngle: Float
    /// Soft extension margin (`0...0.08`) that smoothly eases limb extension near full reach to avoid
    /// hyperextension and IK popping.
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
        headYawDeadzone: Float = 0.4363, // 25 deg
        turnSmoothness: Float = 0.12,
        spineRotationWeight: Float = 0.35,
        maxSpineSegmentAngle: Float = 0.3491, // 20 deg
        shoulderSettingPhaseAngle: Float = 0.5236, // 30 deg
        shoulderFollowWeight: Float = 0.33,
        maxShoulderAngle: Float = 0.4363, // 25 deg
        forearmTwistWeight: Float = 0.65,
        maxWristSwingAngle: Float = 1.0472, // 60 deg
        softReachMargin: Float = 0.025,
        leftElbowPoleOffset: SIMD3<Float> = SIMD3<Float>(0.35, -0.25, -0.45),
        rightElbowPoleOffset: SIMD3<Float> = SIMD3<Float>(-0.35, -0.25, -0.45),
        leftKneePoleOffset: SIMD3<Float> = SIMD3<Float>(0.08, 0.0, 0.55),
        rightKneePoleOffset: SIMD3<Float> = SIMD3<Float>(-0.08, 0.0, 0.55),
        minHipsHeight: Float = 0.35,
        locomotion: VRIKLocomotionConfiguration = VRIKLocomotionConfiguration()
    ) {
        self.headBodyPositionOffset = headBodyPositionOffset
        self.headYawDeadzone = headYawDeadzone
        self.turnSmoothness = turnSmoothness
        self.spineRotationWeight = spineRotationWeight
        self.maxSpineSegmentAngle = maxSpineSegmentAngle
        self.shoulderSettingPhaseAngle = shoulderSettingPhaseAngle
        self.shoulderFollowWeight = shoulderFollowWeight
        self.maxShoulderAngle = maxShoulderAngle
        self.forearmTwistWeight = forearmTwistWeight
        self.maxWristSwingAngle = maxWristSwingAngle
        self.softReachMargin = softReachMargin
        self.leftElbowPoleOffset = leftElbowPoleOffset
        self.rightElbowPoleOffset = rightElbowPoleOffset
        self.leftKneePoleOffset = leftKneePoleOffset
        self.rightKneePoleOffset = rightKneePoleOffset
        self.minHipsHeight = minHipsHeight
        self.locomotion = locomotion
    }
}
