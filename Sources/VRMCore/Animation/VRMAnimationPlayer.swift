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
    private var fadeDuration: Float = 0
    private var fadeElapsed: Float = 0

    public init() {}

    public mutating func play(_ clip: VRMAnimationClip, fadeDuration: Float = 0.0, loop: Bool = true) {
        if fadeDuration > 0, let existing = currentClip {
            previousClip = existing
            previousTime = currentTime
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
        isPlaying = false
        currentTime = 0
        previousClip = nil
    }

    /// Advances playback by `deltaTime` seconds and writes the sampled pose, expressions,
    /// and LookAt target into `pipeline`.
    public mutating func update(deltaTime: Float, applyingTo pipeline: inout VRMUpdatePipeline) {
        guard let clip = currentClip else { return }

        if isPlaying {
            currentTime = advance(time: currentTime, delta: deltaTime * speed, duration: clip.duration, loop: isLooping)
            if let prev = previousClip {
                previousTime = advance(time: previousTime, delta: deltaTime * speed, duration: prev.duration, loop: isLooping)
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
        var allBones = Set(clip.humanoidRotationTracks.keys)
        if let prev = previousClip {
            allBones.formUnion(prev.humanoidRotationTracks.keys)
        }
        for bone in allBones {
            let currRot = clip.humanoidRotationTracks[bone]?.sample(at: currentTime) ?? .identity
            if let prev = previousClip, blendWeight < 1.0 {
                let prevRot = prev.humanoidRotationTracks[bone]?.sample(at: previousTime) ?? .identity
                let blended = VRMQuaternion.slerp(prevRot, currRot, t: blendWeight)
                pipeline.normalizedRig.setNormalizedRotation(blended, for: bone)
            } else {
                pipeline.normalizedRig.setNormalizedRotation(currRot, for: bone)
            }
        }

        // 2. Hips translation delta (height-scaled)
        if let hipsTrack = clip.hipsTranslationTrack {
            let currDelta = hipsTrack.sample(at: currentTime) - clip.hipsRestTranslation
            if let prev = previousClip, blendWeight < 1.0 {
                let prevDelta = prev.hipsTranslationTrack.map { $0.sample(at: previousTime) - prev.hipsRestTranslation } ?? .zero
                let blended = prevDelta + (currDelta - prevDelta) * blendWeight
                pipeline.normalizedRig.setNormalizedHipsTranslationDelta(blended, sourceHipsHeight: clip.hipsHeight)
            } else {
                pipeline.normalizedRig.setNormalizedHipsTranslationDelta(currDelta, sourceHipsHeight: clip.hipsHeight)
            }
        }

        // 3. Expressions (encoded in translation.x per VRMC_vrm_animation-1.0)
        for (exprKey, track) in clip.expressionTracks {
            let currWeight = min(max(track.sample(at: currentTime).x, 0), 1)
            if let prev = previousClip, blendWeight < 1.0 {
                let prevWeight = prev.expressionTracks[exprKey].map { min(max($0.sample(at: previousTime).x, 0), 1) } ?? 0
                let blended = prevWeight + (currWeight - prevWeight) * blendWeight
                pipeline.expressions.setWeight(blended, for: exprKey)
            } else {
                pipeline.expressions.setWeight(currWeight, for: exprKey)
            }
        }

        // 4. LookAt target
        if let lookTrack = clip.lookAtTranslationTrack {
            let currPos = lookTrack.sample(at: currentTime)
            if let prev = previousClip, let prevLook = prev.lookAtTranslationTrack, blendWeight < 1.0 {
                let prevPos = prevLook.sample(at: previousTime)
                pipeline.lookAt.target = .worldPosition(prevPos + (currPos - prevPos) * blendWeight)
            } else {
                pipeline.lookAt.target = .worldPosition(currPos)
            }
        }
    }

    private func advance(time: Float, delta: Float, duration: Float, loop: Bool) -> Float {
        guard duration > 1e-6 else { return 0 }
        var t = time + delta
        if loop {
            t = t.truncatingRemainder(dividingBy: duration)
            if t < 0 { t += duration }
            return t
        }
        return min(max(t, 0), duration)
    }
}
