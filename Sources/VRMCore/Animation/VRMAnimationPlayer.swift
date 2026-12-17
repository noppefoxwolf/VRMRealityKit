import Foundation

/// Plays `VRMAnimationClip` (`.vrma`) assets onto a `VRMUpdatePipeline` with looping,
/// playback speed control, seeking, and smooth cross-fade transitions.
public struct VRMAnimationPlayer: Sendable {
    public private(set) var currentClip: VRMAnimationClip?
    public var currentTime: Float = 0
    public var isPlaying: Bool = false
    public var isLooping: Bool = true
    public var speed: Float = 1.0

    // Cross-fade state
    private var previousClip: VRMAnimationClip?
    private var previousTime: Float = 0
    private var previousIsLooping: Bool = true
    private var previousSpeed: Float = 1.0
    private var fadeDuration: Float = 0
    private var fadeElapsed: Float = 0

    public init() {}

    public mutating func play(_ clip: VRMAnimationClip, fadeDuration: Float = 0.0, loop: Bool = true) {
        if fadeDuration > 0, let existing = currentClip {
            previousClip = existing
            previousTime = currentTime
            previousIsLooping = isLooping
            previousSpeed = speed
            self.fadeDuration = fadeDuration
            self.fadeElapsed = 0
        } else {
            previousClip = nil
            self.fadeDuration = 0
            self.fadeElapsed = 0
        }
        currentClip = clip
        currentTime = 0
        isLooping = loop
        isPlaying = true
    }

    public mutating func pause() {
        isPlaying = false
    }

    public mutating func resume() {
        if currentClip != nil {
            isPlaying = true
        }
    }

    public mutating func stop() {
        currentClip = nil
        isPlaying = false
        currentTime = 0
        previousClip = nil
        fadeDuration = 0
        fadeElapsed = 0
    }

    /// Seeks playback to the specified timestamp in seconds (clamped to `[0, duration]`).
    public mutating func seek(to time: Float) {
        guard let clip = currentClip else {
            currentTime = 0
            return
        }
        if clip.duration > 1e-6 {
            currentTime = min(max(time, 0), clip.duration)
        } else {
            currentTime = 0
        }
    }

    /// Advances playback by `deltaTime` seconds and writes the sampled pose, expressions,
    /// and LookAt target into `pipeline`.
    public mutating func update(deltaTime: Float, applyingTo pipeline: inout VRMUpdatePipeline) {
        guard let clip = currentClip else { return }

        if isPlaying {
            currentTime = advance(time: currentTime, delta: deltaTime * speed, duration: clip.duration, loop: isLooping)
            if let prev = previousClip {
                previousTime = advance(
                    time: previousTime,
                    delta: deltaTime * previousSpeed,
                    duration: prev.duration,
                    loop: previousIsLooping
                )
                fadeElapsed += max(deltaTime, 0)
                if fadeElapsed >= fadeDuration {
                    previousClip = nil
                }
            }
        }

        let blendWeight: Float = (previousClip != nil && fadeDuration > 1e-5)
            ? min(max(fadeElapsed / fadeDuration, 0), 1)
            : 1.0

        // 1. Humanoid normalized rotations
        if let prev = previousClip, blendWeight < 1.0 {
            var allBones = Set(clip.humanoidRotationTracks.keys)
            allBones.formUnion(prev.humanoidRotationTracks.keys)
            for bone in allBones {
                let currRot = clip.humanoidRotationTracks[bone]?.sample(at: currentTime) ?? .identity
                let prevRot = prev.humanoidRotationTracks[bone]?.sample(at: previousTime) ?? .identity
                let blended = VRMQuaternion.slerp(prevRot, currRot, t: blendWeight)
                pipeline.normalizedRig.setNormalizedRotation(blended, for: bone)
            }
        } else {
            for (bone, track) in clip.humanoidRotationTracks {
                pipeline.normalizedRig.setNormalizedRotation(track.sample(at: currentTime), for: bone)
            }
        }

        // 2. Hips translation delta (each clip scaled by its own hipsHeight before cross-fade blending)
        let hasCurrHips = clip.hipsTranslationTrack != nil
        let hasPrevHips = previousClip?.hipsTranslationTrack != nil
        if hasCurrHips || (hasPrevHips && blendWeight < 1.0) {
            let targetHipsHeight = pipeline.normalizedRig.restHipsHeight
            let currScaled: SIMD3<Float>
            if let hipsTrack = clip.hipsTranslationTrack {
                let delta = hipsTrack.sample(at: currentTime) - clip.hipsRestTranslation
                currScaled = delta * (targetHipsHeight / max(abs(clip.hipsHeight), 1e-4))
            } else {
                currScaled = .zero
            }
            if let prev = previousClip, blendWeight < 1.0 {
                let prevScaled: SIMD3<Float>
                if let prevHipsTrack = prev.hipsTranslationTrack {
                    let delta = prevHipsTrack.sample(at: previousTime) - prev.hipsRestTranslation
                    prevScaled = delta * (targetHipsHeight / max(abs(prev.hipsHeight), 1e-4))
                } else {
                    prevScaled = .zero
                }
                let blended = prevScaled + (currScaled - prevScaled) * blendWeight
                pipeline.normalizedRig.setNormalizedHipsTranslationDelta(blended, sourceHipsHeight: targetHipsHeight)
            } else {
                pipeline.normalizedRig.setNormalizedHipsTranslationDelta(currScaled, sourceHipsHeight: targetHipsHeight)
            }
        }

        // 3. Expressions (encoded in translation.x per VRMC_vrm_animation-1.0, fading out tracks absent from new clip)
        if let prev = previousClip, blendWeight < 1.0 {
            var allExpressions = Set(clip.expressionTracks.keys)
            allExpressions.formUnion(prev.expressionTracks.keys)
            for exprKey in allExpressions {
                let currWeight = clip.expressionTracks[exprKey].map { min(max($0.sample(at: currentTime).x, 0), 1) } ?? 0
                let prevWeight = prev.expressionTracks[exprKey].map { min(max($0.sample(at: previousTime).x, 0), 1) } ?? 0
                let blended = prevWeight + (currWeight - prevWeight) * blendWeight
                pipeline.expressions.setWeight(blended, for: exprKey)
            }
        } else {
            for (exprKey, track) in clip.expressionTracks {
                let currWeight = min(max(track.sample(at: currentTime).x, 0), 1)
                pipeline.expressions.setWeight(currWeight, for: exprKey)
            }
        }

        // 4. LookAt target (VRMC_vrm_animation-1.0 encodes gaze in lookAt.node local rotation -> Extrinsic ZXY yaw/pitch)
        if clip.lookAtRotationTrack != nil || (previousClip?.lookAtRotationTrack != nil && blendWeight < 1.0) {
            let currRot = clip.lookAtRotationTrack?.sample(at: currentTime) ?? .identity
            let effectiveRot: VRMQuaternion
            if let prev = previousClip, blendWeight < 1.0 {
                let prevRot = prev.lookAtRotationTrack?.sample(at: previousTime) ?? .identity
                effectiveRot = VRMQuaternion.slerp(prevRot, currRot, t: blendWeight)
            } else {
                effectiveRot = currRot
            }
            let (yawDeg, pitchDeg) = Self.extractLookAtAnglesDegrees(from: effectiveRot)
            pipeline.lookAt.target = .angles(yawDegrees: yawDeg, pitchDegrees: pitchDeg)
        } else if let lookTrack = clip.lookAtTranslationTrack {
            // Legacy fallback when a clip carries translation-based LookAt
            let currPos = lookTrack.sample(at: currentTime)
            if let prev = previousClip, let prevLook = prev.lookAtTranslationTrack, blendWeight < 1.0 {
                let prevPos = prevLook.sample(at: previousTime)
                pipeline.lookAt.target = .worldPosition(prevPos + (currPos - prevPos) * blendWeight)
            } else {
                pipeline.lookAt.target = .worldPosition(currPos)
            }
        }
    }

    /// Converts a VRMA lookAt node local rotation quaternion into `(yawDegrees, pitchDegrees)`
    /// (+yaw = left, +pitch = up matching `VRMLookAtTarget.angles`).
    private static func extractLookAtAnglesDegrees(from rotation: VRMQuaternion) -> (yaw: Float, pitch: Float) {
        let dir = rotation.normalized.act(SIMD3<Float>(0, 0, 1))
        let yawRad = atan2(dir.x, dir.z)
        let horiz = sqrt(dir.x * dir.x + dir.z * dir.z)
        let pitchRad = atan2(dir.y, max(horiz, 1e-6))
        let radToDeg: Float = 180.0 / .pi
        return (yawRad * radToDeg, pitchRad * radToDeg)
    }

    private func advance(time: Float, delta: Float, duration: Float, loop: Bool) -> Float {
        guard duration > 1e-6 else { return 0 }
        let next = time + delta
        if loop {
            var wrapped = next.truncatingRemainder(dividingBy: duration)
            if wrapped < 0 { wrapped += duration }
            return wrapped
        }
        return min(max(next, 0), duration)
    }
}
