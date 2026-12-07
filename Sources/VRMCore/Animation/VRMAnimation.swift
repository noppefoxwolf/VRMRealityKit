import Foundation
import VRMGLTF

// MARK: - VRMC_vrm_animation-1.0 Schema

public struct VRM1AnimationExtension: Sendable, Equatable, Codable {
    public let specVersion: String
    public let humanoid: VRM1AnimationHumanoid?
    public let expressions: VRM1AnimationExpressions?
    public let lookAt: VRM1AnimationNodeRef?
}

public struct VRM1AnimationHumanoid: Sendable, Equatable, Codable {
    public let humanBones: [String: VRM1AnimationNodeRef]
}

public struct VRM1AnimationExpressions: Sendable, Equatable, Codable {
    public let preset: [String: VRM1AnimationNodeRef]?
    public let custom: [String: VRM1AnimationNodeRef]?
}

public struct VRM1AnimationNodeRef: Sendable, Equatable, Codable {
    public let node: Int
}

// MARK: - Keyframed Animation Tracks

public struct VRMVec3Track: Sendable, Equatable {
    public let times: [Float]
    /// For `.linear`/`.step`: `count == times.count`. For `.cubicSpline`: `count == times.count * 3` (`[inTangent, value, outTangent]`).
    public let values: [SIMD3<Float>]
    public let interpolation: GLTFAnimationInterpolation

    public init(times: [Float], values: [SIMD3<Float>], interpolation: GLTFAnimationInterpolation) {
        self.times = times
        self.values = values
        self.interpolation = interpolation
    }

    public func sample(at time: Float) -> SIMD3<Float> {
        guard !times.isEmpty, !values.isEmpty else { return .zero }
        let stride = (interpolation == .cubicSpline) ? 3 : 1
        let valOffset = (interpolation == .cubicSpline) ? 1 : 0

        if time <= times[0] { return values[valOffset] }
        let lastIdx = times.count - 1
        if time >= times[lastIdx] { return values[lastIdx * stride + valOffset] }

        let idx = findSegmentIndex(times: times, time: time)
        let t0 = times[idx]
        let t1 = times[idx + 1]
        let dt = max(t1 - t0, 1e-6)
        let u = (time - t0) / dt

        switch interpolation {
        case .step:
            return values[idx]
        case .linear:
            let v0 = values[idx]
            let v1 = values[idx + 1]
            return v0 + (v1 - v0) * u
        case .cubicSpline:
            let v0 = values[idx * 3 + 1]
            let b0 = values[idx * 3 + 2] // outTangent
            let a1 = values[(idx + 1) * 3] // inTangent
            let v1 = values[(idx + 1) * 3 + 1]
            let u2 = u * u
            let u3 = u2 * u
            let h00 = 2 * u3 - 3 * u2 + 1
            let h10 = u3 - 2 * u2 + u
            let h01 = -2 * u3 + 3 * u2
            let h11 = u3 - u2
            return v0 * h00 + b0 * (dt * h10) + v1 * h01 + a1 * (dt * h11)
        }
    }
}

public struct VRMQuatTrack: Sendable, Equatable {
    public let times: [Float]
    public let values: [VRMQuaternion]
    public let interpolation: GLTFAnimationInterpolation

    public init(times: [Float], values: [VRMQuaternion], interpolation: GLTFAnimationInterpolation) {
        self.times = times
        self.values = values
        self.interpolation = interpolation
    }

    public func sample(at time: Float) -> VRMQuaternion {
        guard !times.isEmpty, !values.isEmpty else { return .identity }
        let stride = (interpolation == .cubicSpline) ? 3 : 1
        let valOffset = (interpolation == .cubicSpline) ? 1 : 0

        if time <= times[0] { return values[valOffset].normalized }
        let lastIdx = times.count - 1
        if time >= times[lastIdx] { return values[lastIdx * stride + valOffset].normalized }

        let idx = findSegmentIndex(times: times, time: time)
        let t0 = times[idx]
        let t1 = times[idx + 1]
        let dt = max(t1 - t0, 1e-6)
        let u = (time - t0) / dt

        switch interpolation {
        case .step:
            return values[idx].normalized
        case .linear:
            return VRMQuaternion.slerp(values[idx], values[idx + 1], t: u)
        case .cubicSpline:
            let v0 = values[idx * 3 + 1]
            let b0 = values[idx * 3 + 2]
            let a1 = values[(idx + 1) * 3]
            let v1 = values[(idx + 1) * 3 + 1]
            let u2 = u * u
            let u3 = u2 * u
            let h00 = 2 * u3 - 3 * u2 + 1
            let h10 = u3 - 2 * u2 + u
            let h01 = -2 * u3 + 3 * u2
            let h11 = u3 - u2
            return VRMQuaternion(
                x: v0.x * h00 + b0.x * dt * h10 + v1.x * h01 + a1.x * dt * h11,
                y: v0.y * h00 + b0.y * dt * h10 + v1.y * h01 + a1.y * dt * h11,
                z: v0.z * h00 + b0.z * dt * h10 + v1.z * h01 + a1.z * dt * h11,
                w: v0.w * h00 + b0.w * dt * h10 + v1.w * h01 + a1.w * dt * h11
            ).normalized
        }
    }
}

private func findSegmentIndex(times: [Float], time: Float) -> Int {
    var low = 0
    var high = times.count - 2
    while low <= high {
        let mid = (low + high) >> 1
        if times[mid] <= time && time <= times[mid + 1] {
            return mid
        } else if times[mid] < time {
            low = mid + 1
        } else {
            high = mid - 1
        }
    }
    return max(0, min(low, times.count - 2))
}

// MARK: - VRMAnimationClip & VRMALoader

public enum VRMAError: Error, Equatable, Sendable {
    case missingVRMAExtension
    case missingAnimation
    case invalidGLB(GLBError)
    case invalidJSON(String)
}

/// Decoded `VRMC_vrm_animation-1.0` clip ready for playback on any VRM avatar via `VRMAnimationPlayer`.
public struct VRMAnimationClip: Sendable, Equatable {
    public let name: String?
    public let duration: Float
    public let hipsHeight: Float
    public let hipsRestTranslation: SIMD3<Float>
    public let hipsTranslationTrack: VRMVec3Track?
    public let humanoidRotationTracks: [VRMHumanoidBone: VRMQuatTrack]
    public let expressionTracks: [VRMExpressionKey: VRMVec3Track]
    public let lookAtTranslationTrack: VRMVec3Track?
}

public enum VRMALoader {
    public static func load(contentsOf url: URL) throws -> VRMAnimationClip {
        let data = try Data(contentsOf: url)
        return try load(data: data)
    }

    public static func load(data: Data) throws -> VRMAnimationClip {
        let glb: GLBContainer
        do {
            glb = try GLBParser.parse(data)
        } catch {
            throw VRMAError.invalidGLB(error)
        }

        let gltf: GLTFDocument
        do {
            gltf = try GLTFDocument.decode(from: glb.jsonChunk)
        } catch {
            throw VRMAError.invalidJSON(String(describing: error))
        }

        guard let extRaw = gltf.extensions?["VRMC_vrm_animation"] else {
            throw VRMAError.missingVRMAExtension
        }
        let ext = try extRaw.decode(VRM1AnimationExtension.self)
        guard let anim = gltf.animations.first else {
            throw VRMAError.missingAnimation
        }

        let reader = GLTFBufferReader(document: gltf, binaryChunk: glb.binaryChunk)

        // Reverse lookup tables: nodeIndex -> bone / expression
        var nodeToBone: [Int: VRMHumanoidBone] = [:]
        var hipsNode: Int?
        for (name, ref) in ext.humanoid?.humanBones ?? [:] {
            if let bone = VRMHumanoidBone(vrmName: name) {
                nodeToBone[ref.node] = bone
                if bone == .hips { hipsNode = ref.node }
            }
        }

        var nodeToExpression: [Int: VRMExpressionKey] = [:]
        for (name, ref) in ext.expressions?.preset ?? [:] {
            if let preset = VRMExpressionPreset(rawValue: name) {
                nodeToExpression[ref.node] = .preset(preset)
            }
        }
        for (name, ref) in ext.expressions?.custom ?? [:] {
            nodeToExpression[ref.node] = .custom(name)
        }

        let lookAtNode = ext.lookAt?.node

        // Rest hips translation & height
        let hipsRestTranslation: SIMD3<Float>
        if let hIdx = hipsNode, hIdx >= 0, hIdx < gltf.nodes.count,
           let t = gltf.nodes[hIdx].translation, t.count >= 3 {
            hipsRestTranslation = SIMD3<Float>(t[0], t[1], t[2])
        } else {
            hipsRestTranslation = SIMD3<Float>(0, 1.0, 0)
        }
        let hipsHeight = max(abs(hipsRestTranslation.y), 1e-4)

        var duration: Float = 0
        var hipsTranslationTrack: VRMVec3Track?
        var humanoidRotationTracks: [VRMHumanoidBone: VRMQuatTrack] = [:]
        var expressionTracks: [VRMExpressionKey: VRMVec3Track] = [:]
        var lookAtTrack: VRMVec3Track?

        for channel in anim.channels {
            guard let targetNode = channel.target.node,
                  channel.sampler >= 0, channel.sampler < anim.samplers.count else {
                continue
            }
            let sampler = anim.samplers[channel.sampler]
            let times = try reader.readFloatScalars(accessorIndex: sampler.input)
            if let maxT = times.last {
                duration = max(duration, maxT)
            }

            switch channel.target.path {
            case .rotation:
                if let bone = nodeToBone[targetNode] {
                    let rawQuats = try reader.readVec4(accessorIndex: sampler.output)
                    let quats = rawQuats.map { VRMQuaternion(x: $0.x, y: $0.y, z: $0.z, w: $0.w) }
                    humanoidRotationTracks[bone] = VRMQuatTrack(
                        times: times,
                        values: quats,
                        interpolation: sampler.interpolation
                    )
                }
            case .translation:
                let vecs = try reader.readVec3(accessorIndex: sampler.output)
                let track = VRMVec3Track(times: times, values: vecs, interpolation: sampler.interpolation)
                if targetNode == hipsNode {
                    hipsTranslationTrack = track
                } else if let exprKey = nodeToExpression[targetNode] {
                    expressionTracks[exprKey] = track
                } else if targetNode == lookAtNode {
                    lookAtTrack = track
                }
            case .scale, .weights:
                break
            }
        }

        return VRMAnimationClip(
            name: anim.name,
            duration: duration,
            hipsHeight: hipsHeight,
            hipsRestTranslation: hipsRestTranslation,
            hipsTranslationTrack: hipsTranslationTrack,
            humanoidRotationTracks: humanoidRotationTracks,
            expressionTracks: expressionTracks,
            lookAtTranslationTrack: lookAtTrack
        )
    }
}
