import Foundation

public struct VRMMorphTargetKey: Sendable, Equatable, Hashable {
    public let node: Int
    public let index: Int

    public init(node: Int, index: Int) {
        self.node = node
        self.index = index
    }
}

public struct VRMMaterialColorOverride: Sendable, Equatable {
    public let material: Int
    public let type: VRMMaterialColorType
    public let targetValue: SIMD4<Float>
    public let weight: Float
}

public struct VRMTextureTransformOverride: Sendable, Equatable {
    public var scale: SIMD2<Float>
    public var offset: SIMD2<Float>
}

public struct VRMExpressionEvaluation: Sendable, Equatable {
    public let effectiveWeights: [VRMExpressionKey: Float]
    public let morphWeights: [VRMMorphTargetKey: Float]
    public let materialColorOverrides: [VRMMaterialColorOverride]
    public let textureTransformOverrides: [Int: VRMTextureTransformOverride]
    /// Effective LookAt weight multiplier (`[0, 1]`) after `overrideLookAt` expressions are applied.
    public let lookAtMultiplier: Float

    public static let empty = VRMExpressionEvaluation(
        effectiveWeights: [:],
        morphWeights: [:],
        materialColorOverrides: [],
        textureTransformOverrides: [:],
        lookAtMultiplier: 1.0
    )
}

/// Evaluates VRM 1.0 expressions with `isBinary`, `overrideBlink`, `overrideLookAt`, and `overrideMouth`.
public struct VRMExpressionRuntime: Sendable {
    public let expressions: [VRMExpressionKey: VRMExpression]
    public private(set) var weights: [VRMExpressionKey: Float] = [:]

    public init(expressions: [VRMExpressionKey: VRMExpression]) {
        self.expressions = expressions
    }

    public mutating func setWeight(_ weight: Float, for key: VRMExpressionKey) {
        let clamped = min(max(weight, 0.0), 1.0)
        if clamped == 0 {
            weights.removeValue(forKey: key)
        } else {
            weights[key] = clamped
        }
    }

    public func weight(for key: VRMExpressionKey) -> Float {
        weights[key] ?? 0.0
    }

    public mutating func reset() {
        weights.removeAll(keepingCapacity: true)
    }

    /// Evaluates all active expressions, applying override rules and accumulating morph/material/UV bindings.
    public func evaluate(additionalLookAtWeights: [VRMExpressionPreset: Float] = [:]) -> VRMExpressionEvaluation {
        if weights.isEmpty && additionalLookAtWeights.isEmpty {
            return .empty
        }
        // 1. Compute raw quantized weights for non-overridden expressions and gather override multipliers
        var blinkMultiplier: Float = 1.0
        var lookAtMultiplier: Float = 1.0
        var mouthMultiplier: Float = 1.0

        var quantizedWeights: [VRMExpressionKey: Float] = [:]
        for (key, rawWeight) in weights {
            guard let expr = expressions[key] else { continue }
            let w = expr.isBinary ? (rawWeight > 0.5 ? 1.0 : 0.0) : min(max(rawWeight, 0), 1)
            quantizedWeights[key] = w
            guard w > 0 else { continue }

            // Skip self-category overrides
            let isPresetBlink = isBlinkKey(key)
            let isPresetLookAt = isLookAtKey(key)
            let isPresetMouth = isMouthKey(key)

            if !isPresetBlink {
                blinkMultiplier = applyOverride(expr.overrideBlink, weight: w, current: blinkMultiplier)
            }
            if !isPresetLookAt {
                lookAtMultiplier = applyOverride(expr.overrideLookAt, weight: w, current: lookAtMultiplier)
            }
            if !isPresetMouth {
                mouthMultiplier = applyOverride(expr.overrideMouth, weight: w, current: mouthMultiplier)
            }
        }

        // Merge LookAt expression weights (respecting isBinary and overrideBlink/overrideMouth)
        for (preset, w) in additionalLookAtWeights where w > 0 {
            let key = VRMExpressionKey.preset(preset)
            let existing = quantizedWeights[key] ?? 0
            let combined = min(max(existing + w, 0), 1)
            let quantized: Float
            if let expr = expressions[key], expr.isBinary {
                quantized = combined > 0.5 ? 1.0 : 0.0
            } else {
                quantized = combined
            }
            quantizedWeights[key] = quantized
            if quantized > 0, let expr = expressions[key] {
                blinkMultiplier = applyOverride(expr.overrideBlink, weight: quantized, current: blinkMultiplier)
                mouthMultiplier = applyOverride(expr.overrideMouth, weight: quantized, current: mouthMultiplier)
            }
        }

        // 2. Apply category multipliers (per VRMC_vrm-1.0, binary expressions MUST suppress to 0.0 on any override)
        var effectiveWeights: [VRMExpressionKey: Float] = [:]
        for (key, w) in quantizedWeights {
            let multiplier: Float
            if isBlinkKey(key) {
                multiplier = blinkMultiplier
            } else if isLookAtKey(key) {
                multiplier = lookAtMultiplier
            } else if isMouthKey(key) {
                multiplier = mouthMultiplier
            } else {
                multiplier = 1.0
            }

            let finalW: Float
            if let expr = expressions[key], expr.isBinary {
                finalW = (multiplier < 1.0) ? 0.0 : w
            } else {
                finalW = w * multiplier
            }

            if finalW > 0 {
                effectiveWeights[key] = min(max(finalW, 0), 1)
            }
        }

        // 3. Accumulate morph targets, material color binds, and texture transform binds
        var morphWeights: [VRMMorphTargetKey: Float] = [:]
        var materialColorOverrides: [VRMMaterialColorOverride] = []
        var textureTransformOverrides: [Int: VRMTextureTransformOverride] = [:]

        let orderedEntries: [(key: VRMExpressionKey, value: Float)] = effectiveWeights.count > 1
            ? effectiveWeights.sorted(by: { $0.key.name < $1.key.name })
            : Array(effectiveWeights)
        for (key, weight) in orderedEntries {
            guard let expr = expressions[key] else { continue }
            for bind in expr.morphTargetBinds {
                let targetKey = VRMMorphTargetKey(node: bind.node, index: bind.index)
                morphWeights[targetKey] = (morphWeights[targetKey] ?? 0) + bind.weight * weight
            }
            for colorBind in expr.materialColorBinds {
                materialColorOverrides.append(VRMMaterialColorOverride(
                    material: colorBind.material,
                    type: colorBind.type,
                    targetValue: colorBind.targetValue,
                    weight: weight
                ))
            }
            for uvBind in expr.textureTransformBinds {
                var current = textureTransformOverrides[uvBind.material] ?? VRMTextureTransformOverride(
                    scale: SIMD2<Float>(1, 1),
                    offset: .zero
                )
                current.scale = SIMD2<Float>(
                    current.scale.x + (uvBind.scale.x - 1.0) * weight,
                    current.scale.y + (uvBind.scale.y - 1.0) * weight
                )
                current.offset += uvBind.offset * weight
                textureTransformOverrides[uvBind.material] = current
            }
        }

        for targetKey in morphWeights.keys {
            morphWeights[targetKey] = min(max(morphWeights[targetKey] ?? 0, 0), 1)
        }

        return VRMExpressionEvaluation(
            effectiveWeights: effectiveWeights,
            morphWeights: morphWeights,
            materialColorOverrides: materialColorOverrides,
            textureTransformOverrides: textureTransformOverrides,
            lookAtMultiplier: lookAtMultiplier
        )
    }

    private func applyOverride(_ type: VRMExpressionOverrideType, weight: Float, current: Float) -> Float {
        switch type {
        case .none: return current
        case .block: return weight > 0 ? 0.0 : current
        case .blend: return max(0.0, current - weight)
        }
    }

    private func isBlinkKey(_ key: VRMExpressionKey) -> Bool {
        if case .preset(let p) = key { return p.isBlink }
        return false
    }

    private func isLookAtKey(_ key: VRMExpressionKey) -> Bool {
        if case .preset(let p) = key { return p.isLookAt }
        return false
    }

    private func isMouthKey(_ key: VRMExpressionKey) -> Bool {
        if case .preset(let p) = key { return p.isMouth }
        return false
    }
}
