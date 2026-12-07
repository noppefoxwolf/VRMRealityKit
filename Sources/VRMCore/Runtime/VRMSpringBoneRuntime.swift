import Foundation

/// Runtime configuration for SpringBone secondary motion physics.
public struct VRMSpringBoneConfiguration: Sendable, Equatable {
    public var isEnabled: Bool
    /// Additional world-space external force (e.g., wind) applied to all spring joints.
    public var externalForce: SIMD3<Float>
    /// Global multiplier for gravity power.
    public var gravityScale: Float
    /// Maximum single integration sub-step (seconds) to guarantee stability during frame drops.
    public var maxSubStepDeltaTime: Float
    /// Maximum number of sub-steps per update call.
    public var maxSubSteps: Int

    public init(
        isEnabled: Bool = true,
        externalForce: SIMD3<Float> = .zero,
        gravityScale: Float = 1.0,
        maxSubStepDeltaTime: Float = 1.0 / 60.0,
        maxSubSteps: Int = 4
    ) {
        self.isEnabled = isEnabled
        self.externalForce = externalForce
        self.gravityScale = gravityScale
        self.maxSubStepDeltaTime = maxSubStepDeltaTime
        self.maxSubSteps = maxSubSteps
    }
}

/// Pure-Swift Verlet integration solver for VRM 1.0 `VRMC_springBone` (and migrated VRM 0.x `secondaryAnimation`).
public struct VRMSpringBoneRuntime: Sendable {
    private struct JointState: Sendable {
        let joint: VRMSpringBoneJoint
        let childNode: Int?
        let initialLocalRotation: VRMQuaternion
        let boneAxis: SIMD3<Float>
        let boneLength: Float
        var prevTail: SIMD3<Float>
        var currentTail: SIMD3<Float>
    }

    private struct SpringChainState: Sendable {
        let centerNode: Int?
        let colliderIndices: [Int]
        var joints: [JointState]
    }

    public let springBone: VRMSpringBone
    public var configuration: VRMSpringBoneConfiguration
    /// Dynamic world-space colliders applied to all springs at runtime (e.g., VR hands).
    public private(set) var externalColliders: [String: VRMExternalSpringBoneCollider] = [:]
    private var chains: [SpringChainState] = []

    public mutating func setExternalCollider(_ collider: VRMExternalSpringBoneCollider) {
        externalColliders[collider.id] = collider
    }

    public mutating func removeExternalCollider(id: String) {
        externalColliders.removeValue(forKey: id)
    }

    public mutating func clearExternalColliders() {
        externalColliders.removeAll()
    }

    public init(
        springBone: VRMSpringBone,
        graph: VRMNodeGraph,
        configuration: VRMSpringBoneConfiguration = VRMSpringBoneConfiguration()
    ) {
        self.springBone = springBone
        self.configuration = configuration
        self.chains = Self.buildChains(from: springBone, graph: graph)
    }

    public mutating func reset(graph: VRMNodeGraph) {
        self.chains = Self.buildChains(from: springBone, graph: graph)
    }

    public mutating func update(deltaTime: Float, graph: inout VRMNodeGraph) {
        guard configuration.isEnabled, deltaTime > 1e-6, !chains.isEmpty else { return }

        let maxStep = max(configuration.maxSubStepDeltaTime, 1e-4)
        let steps = min(max(Int(ceil(deltaTime / maxStep)), 1), max(configuration.maxSubSteps, 1))
        let dt = min(deltaTime, maxStep * Float(steps)) / Float(steps)

        for _ in 0..<steps {
            stepSimulation(dt: dt, graph: &graph)
        }
    }

    private mutating func stepSimulation(dt: Float, graph: inout VRMNodeGraph) {
        for chainIdx in chains.indices {
            let centerNode = chains[chainIdx].centerNode
            let colliderIndices = chains[chainIdx].colliderIndices

            for jIdx in chains[chainIdx].joints.indices {
                let state = chains[chainIdx].joints[jIdx]
                let nodeIdx = state.joint.node
                guard nodeIdx >= 0, nodeIdx < graph.nodeCount else { continue }

                let headWorld = graph.worldPosition(of: nodeIdx)
                let parentWorldRot = graph.parentWorldRotation(of: nodeIdx)

                let currentTailWorld = toWorld(state.currentTail, centerNode: centerNode, graph: graph)
                let prevTailWorld = toWorld(state.prevTail, centerNode: centerNode, graph: graph)

                // 1. Verlet inertia
                let drag = min(max(state.joint.dragForce, 0), 1)
                let inertia = (currentTailWorld - prevTailWorld) * (1.0 - drag)

                // 2. Stiffness restoration toward initial rest pose
                let restDirWorld = (parentWorldRot * state.initialLocalRotation).act(state.boneAxis)
                let stiffness = restDirWorld * (state.joint.stiffness * dt)

                // 3. Gravity + external wind force
                let gravity = vrmNormalize(state.joint.gravityDir, fallback: SIMD3<Float>(0, -1, 0))
                    * (state.joint.gravityPower * configuration.gravityScale)
                let external = (gravity + configuration.externalForce) * dt

                // 4. Integrate & enforce bone length
                var nextTail = currentTailWorld + inertia + stiffness + external
                nextTail = headWorld + vrmNormalize(nextTail - headWorld, fallback: restDirWorld) * state.boneLength

                // 5. Resolve sphere, capsule, plane, and inside collisions
                for colIdx in colliderIndices {
                    guard colIdx >= 0, colIdx < springBone.colliders.count else { continue }
                    let collider = springBone.colliders[colIdx]
                    guard collider.node >= 0, collider.node < graph.nodeCount else { continue }
                    nextTail = resolveCollisionShape(
                        tail: nextTail,
                        head: headWorld,
                        boneLength: state.boneLength,
                        hitRadius: state.joint.hitRadius,
                        shape: collider.shape,
                        colliderMatrix: graph.worldMatrices[collider.node]
                    )
                }
                for extCol in externalColliders.values {
                    nextTail = resolveCollisionShape(
                        tail: nextTail,
                        head: headWorld,
                        boneLength: state.boneLength,
                        hitRadius: state.joint.hitRadius,
                        shape: extCol.shape,
                        colliderMatrix: .identity
                    )
                }

                // 6. Store updated Verlet history (in center or world space)
                chains[chainIdx].joints[jIdx].prevTail = toCenterSpace(currentTailWorld, centerNode: centerNode, graph: graph)
                chains[chainIdx].joints[jIdx].currentTail = toCenterSpace(nextTail, centerNode: centerNode, graph: graph)

                // 7. Compute joint rotation aligning rest boneAxis with (nextTail - headWorld)
                let worldRestRot = (parentWorldRot * state.initialLocalRotation).normalized
                let fromDir = worldRestRot.act(state.boneAxis)
                let toDir = vrmNormalize(nextTail - headWorld, fallback: fromDir)
                let deltaWorldRot = VRMQuaternion(from: fromDir, to: toDir)
                let newLocalRot = (parentWorldRot.inverse * deltaWorldRot * worldRestRot).normalized

                graph.localTransforms[nodeIdx].rotation = newLocalRot
                graph.updateWorldTransforms()
            }
        }
    }

    private func resolveCollisionShape(
        tail: SIMD3<Float>,
        head: SIMD3<Float>,
        boneLength: Float,
        hitRadius: Float,
        shape: VRMSpringBoneColliderShape,
        colliderMatrix colMatrix: VRMMatrix4x4
    ) -> SIMD3<Float> {
        switch shape {
        case .sphere(let offset, let radius):
            let center = colMatrix.transformPoint(offset)
            let minDist = radius + hitRadius
            let diff = tail - center
            let distSq = vrmLengthSquared(diff)
            if distSq < minDist * minDist {
                let dir = vrmNormalize(diff, fallback: SIMD3<Float>(0, 1, 0))
                let pushed = center + dir * minDist
                return head + vrmNormalize(pushed - head, fallback: dir) * boneLength
            }
            return tail

        case .capsule(let offset, let radius, let capsuleTail):
            let p0 = colMatrix.transformPoint(offset)
            let p1 = colMatrix.transformPoint(capsuleTail)
            let closest = closestPointOnSegment(point: tail, a: p0, b: p1)
            let minDist = radius + hitRadius
            let diff = tail - closest
            let distSq = vrmLengthSquared(diff)
            if distSq < minDist * minDist {
                let dir = vrmNormalize(diff, fallback: SIMD3<Float>(0, 1, 0))
                let pushed = closest + dir * minDist
                return head + vrmNormalize(pushed - head, fallback: dir) * boneLength
            }
            return tail

        case .plane(let offset, let normal):
            let origin = colMatrix.transformPoint(offset)
            let worldNormal = vrmNormalize(colMatrix.transformDirection(normal), fallback: SIMD3<Float>(0, 1, 0))
            let dist = vrmDot(tail - origin, worldNormal) - hitRadius
            if dist < 0 {
                let pushed = tail - worldNormal * dist
                return head + vrmNormalize(pushed - head, fallback: worldNormal) * boneLength
            }
            return tail

        case .sphereInside(let offset, let radius):
            let center = colMatrix.transformPoint(offset)
            let maxDist = max(radius - hitRadius, 0)
            let diff = tail - center
            let distSq = vrmLengthSquared(diff)
            if distSq > maxDist * maxDist {
                let dir = vrmNormalize(diff, fallback: SIMD3<Float>(0, 1, 0))
                let pulled = center + dir * maxDist
                return head + vrmNormalize(pulled - head, fallback: dir) * boneLength
            }
            return tail

        case .capsuleInside(let offset, let radius, let capsuleTail):
            let p0 = colMatrix.transformPoint(offset)
            let p1 = colMatrix.transformPoint(capsuleTail)
            let closest = closestPointOnSegment(point: tail, a: p0, b: p1)
            let maxDist = max(radius - hitRadius, 0)
            let diff = tail - closest
            let distSq = vrmLengthSquared(diff)
            if distSq > maxDist * maxDist {
                let dir = vrmNormalize(diff, fallback: SIMD3<Float>(0, 1, 0))
                let pulled = closest + dir * maxDist
                return head + vrmNormalize(pulled - head, fallback: dir) * boneLength
            }
            return tail
        }
    }

    private func closestPointOnSegment(point: SIMD3<Float>, a: SIMD3<Float>, b: SIMD3<Float>) -> SIMD3<Float> {
        let seg = b - a
        let segLenSq = vrmLengthSquared(seg)
        guard segLenSq >= 1e-10 else { return a }
        let t = min(max(vrmDot(point - a, seg) / segLenSq, 0.0), 1.0)
        return a + seg * t
    }

    private func toWorld(_ point: SIMD3<Float>, centerNode: Int?, graph: VRMNodeGraph) -> SIMD3<Float> {
        guard let c = centerNode, c >= 0, c < graph.nodeCount else { return point }
        return graph.worldMatrices[c].transformPoint(point)
    }

    private func toCenterSpace(_ worldPoint: SIMD3<Float>, centerNode: Int?, graph: VRMNodeGraph) -> SIMD3<Float> {
        guard let c = centerNode, c >= 0, c < graph.nodeCount else { return worldPoint }
        let cPos = graph.worldPosition(of: c)
        let cRot = graph.worldRotation(of: c)
        return cRot.inverse.act(worldPoint - cPos)
    }

    private static func buildChains(from springBone: VRMSpringBone, graph: VRMNodeGraph) -> [SpringChainState] {
        var result: [SpringChainState] = []
        for spring in springBone.springs {
            guard !spring.joints.isEmpty else { continue }
            var colliderIndices: [Int] = []
            for groupIdx in spring.colliderGroups {
                if groupIdx >= 0, groupIdx < springBone.colliderGroups.count {
                    colliderIndices.append(contentsOf: springBone.colliderGroups[groupIdx].colliders)
                }
            }

            var jointStates: [JointState] = []
            let count = spring.joints.count
            // Each joint i drives the bone segment from joints[i] -> joints[i+1]
            let activeJointCount = max(count - 1, 1)
            for i in 0..<activeJointCount {
                let joint = spring.joints[i]
                let nodeIdx = joint.node
                guard nodeIdx >= 0, nodeIdx < graph.nodeCount else { continue }

                let childNode: Int? = (i + 1 < count) ? spring.joints[i + 1].node : nil
                let headWorld = graph.worldPosition(of: nodeIdx)
                let tailWorld: SIMD3<Float>
                let boneAxis: SIMD3<Float>
                let boneLength: Float

                if let cIdx = childNode, cIdx >= 0, cIdx < graph.nodeCount {
                    tailWorld = graph.worldPosition(of: cIdx)
                    let localChildPos = graph.restTransforms[cIdx].translation
                    boneLength = max(vrmLength(tailWorld - headWorld), 1e-4)
                    boneAxis = vrmNormalize(localChildPos, fallback: SIMD3<Float>(0, -1, 0))
                } else {
                    // Single-joint spring fallback: virtual 7cm tail along -Y
                    boneLength = 0.07
                    boneAxis = SIMD3<Float>(0, -1, 0)
                    tailWorld = headWorld + graph.worldRotation(of: nodeIdx).act(boneAxis) * boneLength
                }

                let initialTail: SIMD3<Float>
                if let c = spring.center, c >= 0, c < graph.nodeCount {
                    let cPos = graph.worldPosition(of: c)
                    let cRot = graph.worldRotation(of: c)
                    initialTail = cRot.inverse.act(tailWorld - cPos)
                } else {
                    initialTail = tailWorld
                }

                jointStates.append(JointState(
                    joint: joint,
                    childNode: childNode,
                    initialLocalRotation: graph.restTransforms[nodeIdx].rotation,
                    boneAxis: boneAxis,
                    boneLength: boneLength,
                    prevTail: initialTail,
                    currentTail: initialTail
                ))
            }

            if !jointStates.isEmpty {
                result.append(SpringChainState(
                    centerNode: spring.center,
                    colliderIndices: colliderIndices,
                    joints: jointStates
                ))
            }
        }
        return result
    }
}
