#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore

/// RealityKit `Component` controlling `.vrma` (`VRMAnimationClip`) playback on a VRM entity.
public struct VRMAnimationComponent: Component, Sendable {
    /// Currently assigned animation clip, if any.
    public private(set) var clip: VRMAnimationClip?

    /// Whether playback is currently advancing.
    public var isPlaying: Bool

    /// Whether the active clip loops when it reaches the end.
    public var isLooping: Bool

    /// Cross-fade duration (in seconds) used when transitioning to a new clip.
    public var fadeDuration: Float

    /// Playback speed multiplier (`1.0` is normal speed).
    public var speed: Float

    /// Monotonic revision incremented when `play(_:fadeDuration:loop:)` or `stop()` is called.
    internal var playbackRevision: UInt64 = 0

    public init(
        clip: VRMAnimationClip? = nil,
        isPlaying: Bool = false,
        isLooping: Bool = true,
        fadeDuration: Float = 0.2,
        speed: Float = 1.0
    ) {
        self.clip = clip
        self.isPlaying = isPlaying
        self.isLooping = isLooping
        self.fadeDuration = fadeDuration
        self.speed = speed
        if clip != nil {
            self.playbackRevision = 1
        }
    }

    /// Starts playing a `.vrma` animation clip with optional cross-fade and looping.
    public mutating func play(
        _ clip: VRMAnimationClip,
        fadeDuration: Float = 0.2,
        loop: Bool = true
    ) {
        self.clip = clip
        self.fadeDuration = fadeDuration
        self.isLooping = loop
        self.isPlaying = true
        self.playbackRevision &+= 1
    }

    /// Stops playback and clears the active animation clip.
    public mutating func stop() {
        self.clip = nil
        self.isPlaying = false
        self.playbackRevision &+= 1
    }
}
#endif
