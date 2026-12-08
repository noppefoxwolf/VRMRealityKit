import Foundation
import VRMGLTF

// MARK: - VRMC_vrm_animation-1.0 Schema

public struct VRM1AnimationLookAt: Sendable, Equatable, Codable {
    public let node: Int?
    public let offsetFromHeadBone: [Float]?
}

public struct VRM1AnimationExtension: Sendable, Equatable, Codable {
    public let specVersion: String
    public let humanoid: VRM1AnimationHumanoid?
    public let expressions: VRM1AnimationExpressions?
    public let lookAt: VRM1AnimationLookAt?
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
        if times[mid] <= time && time < times[mid + 1] {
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
    public let lookAtRotationTrack: VRMQuatTrack?
    public let lookAtTranslationTrack: VRMVec3Track?

    public init(
        name: String?,
        duration: Float,
        hipsHeight: Float,
        hipsRestTranslation: SIMD3<Float>,
        hipsTranslationTrack: VRMVec3Track?,
        humanoidRotationTracks: [VRMHumanoidBone: VRMQuatTrack],
        expressionTracks: [VRMExpressionKey: VRMVec3Track],
        lookAtRotationTrack: VRMQuatTrack? = nil,
        lookAtTranslationTrack: VRMVec3Track? = nil
    ) {
        self.name = name
        self.duration = duration
        self.hipsHeight = hipsHeight
        self.hipsRestTranslation = hipsRestTranslation
        self.hipsTranslationTrack = hipsTranslationTrack
        self.humanoidRotationTracks = humanoidRotationTracks
        self.expressionTracks = expressionTracks
        self.lookAtRotationTrack = lookAtRotationTrack
        self.lookAtTranslationTrack = lookAtTranslationTrack
    }
}

public enum VRMALoader {
    public static func load(contentsOf url: URL) throws -> VRMAnimationClip {
        let data = try Data(contentsOf: url)
        return try load(data: data)
    }

    public static func load(data: Data) throws -> VRMAnimationClip {
        let clips = try loadAll(data: data)
        guard let first = clips.first else {
            throw VRMAError.missingAnimation
        }
        return first
    }

    public static func loadAll(contentsOf url: URL) throws -> [VRMAnimationClip] {
        let data = try Data(contentsOf: url)
        return try loadAll(data: data)
    }

    /// Decodes all animation clips contained in a `.vrma` (`VRMC_vrm_animation-1.0`) GLB payload.
    public static func loadAll(data: Data) throws -> [VRMAnimationClip] {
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
        guard !gltf.animations.isEmpty else {
            throw VRMAError.missingAnimation
        }

        let reader = GLTFBufferReader(document: gltf, binaryChunk: glb.binaryChunk)

        // Build source rest node graph to normalize source rest rotations and compute model-space hips height
        var restTransforms: [VRMTransform] = []
        restTransforms.reserveCapacity(gltf.nodes.count)
        var parents = [Int?](repeating: nil, count: gltf.nodes.count)
        var children = [[Int]](repeating: [], count: gltf.nodes.count)
        for (idx, node) in gltf.nodes.enumerated() {
            let transform: VRMTransform
            if let mat = node.matrix, mat.count == 16 {
                transform = VRMMatrix4x4(columnMajor: mat).decomposedTransform()
            } else {
                let t = node.translation.flatMap { $0.count >= 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil } ?? .zero
                let r = node.rotation.map { VRMQuaternion(array: $0).normalized } ?? .identity
                let s = node.scale.flatMap { $0.count >= 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil } ?? SIMD3<Float>(1, 1, 1)
                transform = VRMTransform(translation: t, rotation: r, scale: s)
            }
            restTransforms.append(transform)
            for c in node.children where c >= 0 && c < gltf.nodes.count {
                parents[c] = idx
                children[idx].append(c)
            }
        }
        let restGraph = VRMNodeGraph(restTransforms: restTransforms, parents: parents, children: children)

        // Reverse lookup tables (ignoring spec-forbidden leftEye/rightEye and look* presets)
        var nodeToBone: [Int: VRMHumanoidBone] = [:]
        var hipsNode: Int?
        for (name, ref) in ext.humanoid?.humanBones ?? [:] {
            if let bone = VRMHumanoidBone(vrm1Name: name), bone != .leftEye && bone != .rightEye {
                nodeToBone[ref.node] = bone
                if bone == .hips { hipsNode = ref.node }
            }
        }

        var nodeToExpression: [Int: VRMExpressionKey] = [:]
        for (name, ref) in ext.expressions?.preset ?? [:] {
            if let preset = VRMExpressionPreset(rawValue: name), !preset.isLookAt {
                nodeToExpression[ref.node] = .preset(preset)
            }
        }
        for (name, ref) in ext.expressions?.custom ?? [:] {
            nodeToExpression[ref.node] = .custom(name)
        }

        let lookAtNode = ext.lookAt?.node

        // World/model-space rest hips position & height via FK
        let hipsRestTranslation: SIMD3<Float>
        let hipsParentModelMatrix: VRMMatrix4x4
        if let hIdx = hipsNode, hIdx >= 0, hIdx < restGraph.nodeCount {
            hipsRestTranslation = restGraph.modelMatrices[hIdx].transformPoint(.zero)
            if let pIdx = restGraph.parents[hIdx], pIdx >= 0, pIdx < restGraph.nodeCount {
                hipsParentModelMatrix = restGraph.modelMatrices[pIdx]
            } else {
                hipsParentModelMatrix = .identity
            }
        } else {
            hipsRestTranslation = SIMD3<Float>(0, 1.0, 0)
            hipsParentModelMatrix = .identity
        }
        let hipsHeight = max(abs(hipsRestTranslation.y), 1e-4)

        var clips: [VRMAnimationClip] = []
        clips.reserveCapacity(gltf.animations.count)

        for anim in gltf.animations {
            var duration: Float = 0
            var hipsTranslationTrack: VRMVec3Track?
            var humanoidRotationTracks: [VRMHumanoidBone: VRMQuatTrack] = [:]
            var expressionTracks: [VRMExpressionKey: VRMVec3Track] = [:]
            var lookAtRotationTrack: VRMQuatTrack?
            var lookAtTranslationTrack: VRMVec3Track?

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
                    let rawQuats = try reader.readVec4(accessorIndex: sampler.output)
                    if let bone = nodeToBone[targetNode], targetNode >= 0, targetNode < restGraph.nodeCount {
                        // Normalize source local rotation into VRM 1.0 Normalized Pose Space:
                        // q_norm = W_src * L_src^-1 * q_local * W_src^-1
                        let wSrc = restGraph.worldRotations[targetNode].normalized
                        let lSrcInv = restGraph.restTransforms[targetNode].rotation.normalized.inverse
                        let prefix = (wSrc * lSrcInv).normalized
                        let wSrcInv = wSrc.inverse
                        let isCubic = (sampler.interpolation == .cubicSpline)
                        let quats = rawQuats.enumerated().map { idx, q -> VRMQuaternion in
                            let qRaw = VRMQuaternion(x: q.x, y: q.y, z: q.z, w: q.w)
                            if isCubic && (idx % 3 != 1) {
                                // CUBICSPLINE in/out tangents are derivatives (dq/dt), not unit quaternions
                                return prefix * qRaw * wSrcInv
                            }
                            return (prefix * qRaw.normalized * wSrcInv).normalized
                        }
                        humanoidRotationTracks[bone] = VRMQuatTrack(
                            times: times,
                            values: quats,
                            interpolation: sampler.interpolation
                        )
                    } else if targetNode == lookAtNode {
                        let isCubic = (sampler.interpolation == .cubicSpline)
                        let quats = rawQuats.enumerated().map { idx, q -> VRMQuaternion in
                            let qRaw = VRMQuaternion(x: q.x, y: q.y, z: q.z, w: q.w)
                            return (isCubic && idx % 3 != 1) ? qRaw : qRaw.normalized
                        }
                        lookAtRotationTrack = VRMQuatTrack(
                            times: times,
                            values: quats,
                            interpolation: sampler.interpolation
                        )
                    }
                case .translation:
                    let vecs = try reader.readVec3(accessorIndex: sampler.output)
                    if targetNode == hipsNode {
                        let isCubic = (sampler.interpolation == .cubicSpline)
                        let modelVecs = vecs.enumerated().map { idx, v -> SIMD3<Float> in
                            (isCubic && idx % 3 != 1)
                                ? hipsParentModelMatrix.transformDirection(v)
                                : hipsParentModelMatrix.transformPoint(v)
                        }
                        hipsTranslationTrack = VRMVec3Track(
                            times: times,
                            values: modelVecs,
                            interpolation: sampler.interpolation
                        )
                    } else if let exprKey = nodeToExpression[targetNode] {
                        expressionTracks[exprKey] = VRMVec3Track(
                            times: times,
                            values: vecs,
                            interpolation: sampler.interpolation
                        )
                    } else if targetNode == lookAtNode {
                        lookAtTranslationTrack = VRMVec3Track(
                            times: times,
                            values: vecs,
                            interpolation: sampler.interpolation
                        )
                    }
                case .scale, .weights:
                    break
                }
            }

            clips.append(VRMAnimationClip(
                name: anim.name,
                duration: duration,
                hipsHeight: hipsHeight,
                hipsRestTranslation: hipsRestTranslation,
                hipsTranslationTrack: hipsTranslationTrack,
                humanoidRotationTracks: humanoidRotationTracks,
                expressionTracks: expressionTracks,
                lookAtRotationTrack: lookAtRotationTrack,
                lookAtTranslationTrack: lookAtTranslationTrack
            ))
        }

        return clips
    }
}
