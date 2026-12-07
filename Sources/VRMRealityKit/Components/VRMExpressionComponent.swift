#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore

/// RealityKit `Component` storing VRM expression weights (morph targets, material colors, and UV transforms).
///
/// Mutate weights directly on the entity's component and `VRMSystem` applies them each frame:
/// ```swift
/// avatar.components[VRMExpressionComponent.self]?[.happy] = 0.7
/// ```
public struct VRMExpressionComponent: Component, Sendable, Equatable {
    /// Active expression weights keyed by preset or custom expression name (0.0...1.0).
    public var weights: [VRMExpressionKey: Float]

    public init(weights: [VRMExpressionKey: Float] = [:]) {
        self.weights = weights
    }

    public subscript(_ preset: VRMExpressionPreset) -> Float {
        get { weights[.preset(preset)] ?? 0.0 }
        set {
            let clamped = min(max(newValue, 0.0), 1.0)
            if clamped == 0.0 {
                weights.removeValue(forKey: .preset(preset))
            } else {
                weights[.preset(preset)] = clamped
            }
        }
    }

    public subscript(_ key: VRMExpressionKey) -> Float {
        get { weights[key] ?? 0.0 }
        set {
            let clamped = min(max(newValue, 0.0), 1.0)
            if clamped == 0.0 {
                weights.removeValue(forKey: key)
            } else {
                weights[key] = clamped
            }
        }
    }

    /// Resets all expression weights to `0.0`.
    public mutating func reset() {
        weights.removeAll()
    }
}
#endif
