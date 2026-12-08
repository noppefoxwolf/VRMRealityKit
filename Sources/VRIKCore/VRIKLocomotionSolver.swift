import Foundation

/// Per-foot state for alternating procedural locomotion (inspired by VR procedural foot solvers).
public struct VRIKFootStepState: Sendable, Equatable {
    public var oldPosition: SIMD3<Float>
    public var currentPosition: SIMD3<Float>
    public var targetPosition: SIMD3<Float>
    /// Normalized step progress in `0...1` (`1.0` = planted).
    public var progress: Float

    public var isMoving: Bool { progress < 1.0 }

    public init(position: SIMD3<Float>) {
        self.oldPosition = position
        self.currentPosition = position
        self.targetPosition = position
        self.progress = 1.0
    }
}

/// Procedural two-foot stepping state machine for 3-point VR tracking (head + hands, no foot trackers).
///
/// Feet alternate steps (`!otherFoot.isMoving`) when the ideal planted position drifts farther than
/// `stepDistance` from the current foot placement, lifting along a sine arc of height `stepHeight`.
public struct VRIKLocomotionState: Sendable, Equatable {
    public var leftFoot: VRIKFootStepState
    public var rightFoot: VRIKFootStepState
    public var leftFootSpacing: Float
    public var rightFootSpacing: Float
    /// Default ankle/foot height derived from the avatar's rest pose when `configuration.footYOffset` is `nil`.
    public var restFootYOffset: Float
    public var isInitialized: Bool

    public init(
        leftFootSpacing: Float = 0.10,
        rightFootSpacing: Float = -0.10,
        restFootYOffset: Float = 0.08
    ) {
        self.leftFoot = VRIKFootStepState(position: SIMD3<Float>(leftFootSpacing, restFootYOffset, 0))
        self.rightFoot = VRIKFootStepState(position: SIMD3<Float>(rightFootSpacing, restFootYOffset, 0))
        self.leftFootSpacing = leftFootSpacing
        self.rightFootSpacing = rightFootSpacing
        self.restFootYOffset = restFootYOffset
        self.isInitialized = false
    }

    public mutating func reset(leftPosition: SIMD3<Float>, rightPosition: SIMD3<Float>) {
        leftFoot = VRIKFootStepState(position: leftPosition)
        rightFoot = VRIKFootStepState(position: rightPosition)
        isInitialized = true
    }

    /// Advances procedural foot targets by `deltaTime` seconds and returns `(leftTarget, rightTarget)`.
    public mutating func update(
        bodyPosition: SIMD3<Float>,
        bodyForward: SIMD3<Float>,
        bodyRight: SIMD3<Float>,
        floorY: Float,
        deltaTime: Float,
        configuration: VRIKLocomotionConfiguration
    ) -> (left: SIMD3<Float>, right: SIMD3<Float>) {
        let footY = floorY + (configuration.footYOffset ?? restFootYOffset)
        let idealLeft = SIMD3<Float>(
            bodyPosition.x + bodyRight.x * leftFootSpacing,
            footY,
            bodyPosition.z + bodyRight.z * leftFootSpacing
        )
        let idealRight = SIMD3<Float>(
            bodyPosition.x + bodyRight.x * rightFootSpacing,
            footY,
            bodyPosition.z + bodyRight.z * rightFootSpacing
        )

        if !isInitialized {
            reset(leftPosition: idealLeft, rightPosition: idealRight)
            return (leftFoot.currentPosition, rightFoot.currentPosition)
        }

        let dt = max(deltaTime, 0)

        // Update left foot (only starts stepping if right foot is planted)
        updateFoot(
            foot: &leftFoot,
            otherIsMoving: rightFoot.isMoving,
            idealPoint: idealLeft,
            bodyForward: bodyForward,
            deltaTime: dt,
            configuration: configuration
        )

        // Update right foot (only starts stepping if left foot is planted)
        updateFoot(
            foot: &rightFoot,
            otherIsMoving: leftFoot.isMoving,
            idealPoint: idealRight,
            bodyForward: bodyForward,
            deltaTime: dt,
            configuration: configuration
        )

        return (leftFoot.currentPosition, rightFoot.currentPosition)
    }

    private func updateFoot(
        foot: inout VRIKFootStepState,
        otherIsMoving: Bool,
        idealPoint: SIMD3<Float>,
        bodyForward: SIMD3<Float>,
        deltaTime: Float,
        configuration: VRIKLocomotionConfiguration
    ) {
        let planarDelta = SIMD3<Float>(
            idealPoint.x - foot.targetPosition.x,
            0,
            idealPoint.z - foot.targetPosition.z
        )
        let dist = vrikLength(planarDelta)

        if dist > configuration.stepDistance && !otherIsMoving && !foot.isMoving {
            foot.progress = 0.0
            foot.oldPosition = foot.currentPosition
            let moveDir = vrikNormalize(planarDelta, fallback: bodyForward)
            let forwardFlat = vrikNormalize(SIMD3<Float>(bodyForward.x, 0, bodyForward.z), fallback: SIMD3<Float>(0, 0, 1))
            let cosAngle = abs(vrikDot(forwardFlat, moveDir))
            // cos(50 deg) ~= 0.6428 -> forward/backward stride vs lateral sidestep
            let stride = cosAngle > 0.6428 ? configuration.stepLength : configuration.sideStepLength
            foot.targetPosition = SIMD3<Float>(
                idealPoint.x + moveDir.x * stride,
                idealPoint.y,
                idealPoint.z + moveDir.z * stride
            )
        }

        if foot.progress < 1.0 {
            let nextProgress = min(foot.progress + deltaTime * configuration.stepSpeed, 1.0)
            // Smoothstep horizontally for gentler foot launch/plant, sine arc vertically for lift.
            let smoothT = nextProgress * nextProgress * (3.0 - 2.0 * nextProgress)
            var pos = vrikLerp(foot.oldPosition, foot.targetPosition, t: smoothT)
            pos.y += sin(nextProgress * .pi) * configuration.stepHeight
            foot.currentPosition = pos
            foot.progress = nextProgress
            if foot.progress >= 1.0 {
                foot.oldPosition = foot.targetPosition
                foot.currentPosition = foot.targetPosition
            }
        } else {
            foot.oldPosition = foot.targetPosition
            foot.currentPosition = foot.targetPosition
        }
    }
}
