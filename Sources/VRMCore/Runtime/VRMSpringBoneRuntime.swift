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
        /// Bone length in the joint's local rest space (scaled dynamically by world scale each frame).
        let localBoneLength: Float
        var prevTail: SIMD3<Float>
        var currentTail: SIMD3<Float>
    }

    private struct SpringChainState: Sendable {
        let springIndex: Int
        let springName: String?
        let centerNode: Int?
        let colliderIndices: [Int]
        let rootDepth: Int
        var joints: [JointState]
    }

    private enum WorldColliderShape: Sendable {
        case none
        case sphere(center: SIMD3<Float>, radius: Float)
        case capsule(p0: SIMD3<Float>, p1: SIMD3<Float>, radius: Float)
        case plane(origin: SIMD3<Float>, normal: SIMD3<Float>)
        case sphereInside(center: SIMD3<Float>, radius: Float)
        case capsuleInside(p0: SIMD3<Float>, p1: SIMD3<Float>, radius: Float)
    }

    public private(set) var springBone: VRMSpringBone
    public var configuration: VRMSpringBoneConfiguration
    /// Dynamic world-space colliders applied to all springs at runtime (e.g., VR hands).
    public private(set) var externalColliders: [String: VRMExternalSpringBoneCollider] = [:]
    private var chains: [SpringChainState] = []
    private var worldColliderCache: [WorldColliderShape] = []

    public mutating func setExternalCollider(_ collider: VRMExternalSpringBoneCollider) {
        externalColliders[collider.id] = collider
    }

    public mutating func removeExternalCollider(id: String) {
        externalColliders.removeValue(forKey: id)
    }

    public mutating func clearExternalColliders() {
        externalColliders.removeAll(keepingCapacity: true)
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

    /// Replaces the SpringBone definition at runtime and rebuilds all Verlet chains
    /// (equivalent to UniVRM's `ReconstructSpringBone`).
    public mutating func reconstruct(springBone: VRMSpringBone, graph: VRMNodeGraph) {
        self.springBone = springBone
        self.chains = Self.buildChains(from: springBone, graph: graph)
    }

    public mutating func update(deltaTime: Float, graph: inout VRMNodeGraph) {
        guard configuration.isEnabled, !chains.isEmpty else { return }
        if deltaTime <= 1e-6 {
            applyCurrentTails(to: &graph)
            return
        }

        let maxStep = max(configuration.maxSubStepDeltaTime, 1e-4)
        let steps = min(max(Int(ceil(deltaTime / maxStep)), 1), max(configuration.maxSubSteps, 1))
        let dt = min(deltaTime, maxStep * Float(steps)) / Float(steps)

        for _ in 0..<steps {
            stepSimulation(dt: dt, graph: &graph)
        }
    }

    /// Re-applies stored `currentTail` rotations when `deltaTime == 0` so SpringBones do not snap to rest pose.
    private func applyCurrentTails(to graph: inout VRMNodeGraph) {
        for chain in chains {
            for state in chain.joints {
                let nodeIdx = state.joint.node
                guard nodeIdx >= 0, nodeIdx < graph.nodeCount else { continue }
                let headWorld = graph.worldPosition(of: nodeIdx)
                let parentWorldRot = graph.parentWorldRotation(of: nodeIdx)
                let tailWorld = toWorld(state.currentTail, centerNode: chain.centerNode, graph: graph)
                let worldRestRot = (parentWorldRot * state.initialLocalRotation).normalized
                let fromDir = worldRestRot.act(state.boneAxis)
                let toDir = vrmNormalize(tailWorld - headWorld, fallback: fromDir)
                let deltaWorldRot = VRMQuaternion(from: fromDir, to: toDir)
                graph.localTransforms[nodeIdx].rotation = (parentWorldRot.inverse * deltaWorldRot * worldRestRot).normalized
                graph.updateWorldTransforms(from: nodeIdx)
            }
        }
    }

    private mutating func updateWorldColliderCache(graph: VRMNodeGraph) {
        let count = springBone.colliders.count
        if worldColliderCache.count != count {
            worldColliderCache = [WorldColliderShape](repeating: .none, count: count)
        }
        for i in 0..<count {
            let collider = springBone.colliders[i]
            guard collider.node >= 0, collider.node < graph.nodeCount else {
                worldColliderCache[i] = .none
                continue
            }
            let colMatrix = graph.worldMatrices[collider.node]
            let colScale = Self.maxWorldScale(of: colMatrix)
            switch collider.shape {
            case .sphere(let offset, let radius):
                worldColliderCache[i] = .sphere(center: colMatrix.transformPoint(offset), radius: radius * colScale)
            case .capsule(let offset, let radius, let capsuleTail):
                worldColliderCache[i] = .capsule(
                    p0: colMatrix.transformPoint(offset),
                    p1: colMatrix.transformPoint(capsuleTail),
                    radius: radius * colScale
                )
            case .plane(let offset, let normal):
                worldColliderCache[i] = .plane(
                    origin: colMatrix.transformPoint(offset),
                    normal: colMatrix.transformNormal(normal)
                )
            case .sphereInside(let offset, let radius):
                worldColliderCache[i] = .sphereInside(center: colMatrix.transformPoint(offset), radius: radius * colScale)
            case .capsuleInside(let offset, let radius, let capsuleTail):
                worldColliderCache[i] = .capsuleInside(
                    p0: colMatrix.transformPoint(offset),
                    p1: colMatrix.transformPoint(capsuleTail),
                    radius: radius * colScale
                )
            }
        }
    }

    private mutating func stepSimulation(dt: Float, graph: inout VRMNodeGraph) {
        updateWorldColliderCache(graph: graph)
        let hasExternalColliders = !externalColliders.isEmpty

        for chainIdx in chains.indices {
            let centerNode = chains[chainIdx].centerNode
            let colliderIndices = chains[chainIdx].colliderIndices
            let centerMatrix: VRMMatrix4x4?
            let centerInverse: VRMMatrix4x4?
            if let c = centerNode, c >= 0, c < graph.nodeCount {
                let m = graph.worldMatrices[c]
                centerMatrix = m
                centerInverse = m.inverse
            } else {
                centerMatrix = nil
                centerInverse = nil
            }

            let sIndex = chains[chainIdx].springIndex
            let sName = chains[chainIdx].springName

            for jIdx in chains[chainIdx].joints.indices {
                let state = chains[chainIdx].joints[jIdx]
                let nodeIdx = state.joint.node
                guard nodeIdx >= 0, nodeIdx < graph.nodeCount else { continue }

                let headWorld = graph.worldPosition(of: nodeIdx)
                let parentWorldRot = graph.parentWorldRotation(of: nodeIdx)
                let jointScale = Self.maxWorldScale(of: graph.worldMatrices[nodeIdx])
                let worldBoneLength = max(state.localBoneLength * jointScale, 1e-4)
                let worldHitRadius = state.joint.hitRadius * jointScale

                let currentTailWorld = centerMatrix?.transformPoint(state.currentTail) ?? state.currentTail
                let prevTailWorld = centerMatrix?.transformPoint(state.prevTail) ?? state.prevTail

                // 1. Verlet inertia
                let drag = min(max(state.joint.dragForce, 0), 1)
                let inertia = (currentTailWorld - prevTailWorld) * (1.0 - drag)

                // 2. Stiffness restoration toward initial rest pose (scaled by jointScale)
                let worldRestRot = (parentWorldRot * state.initialLocalRotation).normalized
                let restDirWorld = worldRestRot.act(state.boneAxis)
                let stiffness = restDirWorld * (state.joint.stiffness * jointScale * dt)

                // 3. Gravity + external wind force (scaled by jointScale for scaled avatars)
                let gravity = vrmNormalize(state.joint.gravityDir, fallback: SIMD3<Float>(0, -1, 0))
                    * (state.joint.gravityPower * configuration.gravityScale)
                let external = (gravity + configuration.externalForce) * (jointScale * dt)

                // 4. Integrate & enforce world-scaled bone length
                var nextTail = currentTailWorld + inertia + stiffness + external
                nextTail = headWorld + vrmNormalize(nextTail - headWorld, fallback: restDirWorld) * worldBoneLength

                // 5. Resolve sphere, capsule, plane, and inside collisions using pre-transformed world colliders
                for colIdx in colliderIndices {
                    guard colIdx >= 0, colIdx < worldColliderCache.count else { continue }
                    nextTail = resolveWorldCollisionShape(
                        tail: nextTail,
                        head: headWorld,
                        boneLength: worldBoneLength,
                        hitRadius: worldHitRadius,
                        shape: worldColliderCache[colIdx]
                    )
                }
                if hasExternalColliders {
                    for extCol in externalColliders.values where extCol.applies(toSpringIndex: sIndex, name: sName) {
                        nextTail = resolveCollisionShape(
                            tail: nextTail,
                            head: headWorld,
                            boneLength: worldBoneLength,
                            hitRadius: worldHitRadius,
                            shape: extCol.shape,
                            colliderMatrix: .identity
                        )
                    }
                }

                // 6. Store updated Verlet history (in center or world space using cached affine inverse)
                chains[chainIdx].joints[jIdx].prevTail = centerInverse?.transformPoint(currentTailWorld) ?? currentTailWorld
                chains[chainIdx].joints[jIdx].currentTail = centerInverse?.transformPoint(nextTail) ?? nextTail

                // 7. Compute joint rotation aligning rest boneAxis with (nextTail - headWorld)
                let toDir = vrmNormalize(nextTail - headWorld, fallback: restDirWorld)
                let deltaWorldRot = VRMQuaternion(from: restDirWorld, to: toDir)
                let newLocalRot = (parentWorldRot.inverse * deltaWorldRot * worldRestRot).normalized

                graph.localTransforms[nodeIdx].rotation = newLocalRot
                graph.updateWorldTransforms(from: nodeIdx)
            }
        }
    }

    private func resolveWorldCollisionShape(
        tail: SIMD3<Float>,
        head: SIMD3<Float>,
        boneLength: Float,
        hitRadius: Float,
        shape: WorldColliderShape
    ) -> SIMD3<Float> {
        switch shape {
        case .none:
            return tail
        case .sphere(let center, let radius):
            let minDist = radius + hitRadius
            let diff = tail - center
            let distSq = vrmLengthSquared(diff)
            if distSq < minDist * minDist {
                let dir = vrmNormalize(diff, fallback: SIMD3<Float>(0, 1, 0))
                let pushed = center + dir * minDist
                return head + vrmNormalize(pushed - head, fallback: dir) * boneLength
            }
            return tail
        case .capsule(let p0, let p1, let radius):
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
        case .plane(let origin, let worldNormal):
            let dist = vrmDot(tail - origin, worldNormal) - hitRadius
            if dist < 0 {
                let pushed = tail - worldNormal * dist
                return head + vrmNormalize(pushed - head, fallback: worldNormal) * boneLength
            }
            return tail
        case .sphereInside(let center, let radius):
            let maxDist = max(radius - hitRadius, 0)
            let diff = tail - center
            let distSq = vrmLengthSquared(diff)
            if distSq > maxDist * maxDist {
                let dir = vrmNormalize(diff, fallback: SIMD3<Float>(0, 1, 0))
                let pulled = center + dir * maxDist
                return head + vrmNormalize(pulled - head, fallback: dir) * boneLength
            }
            return tail
        case .capsuleInside(let p0, let p1, let radius):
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

    private func resolveCollisionShape(
        tail: SIMD3<Float>,
        head: SIMD3<Float>,
        boneLength: Float,
        hitRadius: Float,
        shape: VRMSpringBoneColliderShape,
        colliderMatrix colMatrix: VRMMatrix4x4
    ) -> SIMD3<Float> {
        let colScale = Self.maxWorldScale(of: colMatrix)

        switch shape {
        case .sphere(let offset, let radius):
            let center = colMatrix.transformPoint(offset)
            let minDist = radius * colScale + hitRadius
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
            let minDist = radius * colScale + hitRadius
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
            let worldNormal = colMatrix.transformNormal(normal)
            let dist = vrmDot(tail - origin, worldNormal) - hitRadius
            if dist < 0 {
                let pushed = tail - worldNormal * dist
                return head + vrmNormalize(pushed - head, fallback: worldNormal) * boneLength
            }
            return tail

        case .sphereInside(let offset, let radius):
            let center = colMatrix.transformPoint(offset)
            let maxDist = max(radius * colScale - hitRadius, 0)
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
            let maxDist = max(radius * colScale - hitRadius, 0)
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
        return graph.worldMatrices[c].inverse.transformPoint(worldPoint)
    }

    private static func maxWorldScale(of matrix: VRMMatrix4x4) -> Float {
        let sx = vrmLength(SIMD3<Float>(matrix.c0.x, matrix.c0.y, matrix.c0.z))
        let sy = vrmLength(SIMD3<Float>(matrix.c1.x, matrix.c1.y, matrix.c1.z))
        let sz = vrmLength(SIMD3<Float>(matrix.c2.x, matrix.c2.y, matrix.c2.z))
        return max(max(sx, max(sy, sz)), 1e-4)
    }

    private static func ancestorDepth(of nodeIndex: Int, parents: [Int?]) -> Int {
        var depth = 0
        var curr = nodeIndex
        var guardSteps = 0
        while curr >= 0, curr < parents.count, let parent = parents[curr], guardSteps < parents.count {
            depth += 1
            curr = parent
            guardSteps += 1
        }
        return depth
    }

    private static func buildChains(from springBone: VRMSpringBone, graph: VRMNodeGraph) -> [SpringChainState] {
        var result: [SpringChainState] = []
        for (springIdx, spring) in springBone.springs.enumerated() {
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
            let activeJointCount = spring.hasVirtualTail ? count : max(count - 1, 1)
            for i in 0..<activeJointCount {
                let joint = spring.joints[i]
                let nodeIdx = joint.node
                guard nodeIdx >= 0, nodeIdx < graph.nodeCount else { continue }

                let childNode: Int? = (i + 1 < count) ? spring.joints[i + 1].node : nil
                let tailWorld: SIMD3<Float>
                let boneAxis: SIMD3<Float>
                let localBoneLength: Float

                if let cIdx = childNode, cIdx >= 0, cIdx < graph.nodeCount {
                    tailWorld = graph.worldPosition(of: cIdx)
                    // Transform tail into head's local rest space (works for both direct and non-direct descendants)
                    let localTail = graph.worldMatrices[nodeIdx].inverse.transformPoint(tailWorld)
                    localBoneLength = max(vrmLength(localTail), 1e-4)
                    boneAxis = vrmNormalize(localTail, fallback: SIMD3<Float>(0, -1, 0))
                } else {
                    // Virtual 7cm tail along local bone offset (fallback -Y) per UniVRM VRM 0.x spec
                    localBoneLength = 0.07
                    let localPos = graph.restTransforms[nodeIdx].translation
                    boneAxis = vrmLengthSquared(localPos) > 1e-6
                        ? vrmNormalize(localPos, fallback: SIMD3<Float>(0, -1, 0))
                        : SIMD3<Float>(0, -1, 0)
                    tailWorld = graph.worldMatrices[nodeIdx].transformPoint(boneAxis * localBoneLength)
                }

                let initialTail: SIMD3<Float>
                if let c = spring.center, c >= 0, c < graph.nodeCount {
                    initialTail = graph.worldMatrices[c].inverse.transformPoint(tailWorld)
                } else {
                    initialTail = tailWorld
                }

                jointStates.append(JointState(
                    joint: joint,
                    childNode: childNode,
                    initialLocalRotation: graph.restTransforms[nodeIdx].rotation,
                    boneAxis: boneAxis,
                    localBoneLength: localBoneLength,
                    prevTail: initialTail,
                    currentTail: initialTail
                ))
            }

            if !jointStates.isEmpty {
                let rootDepth = ancestorDepth(of: jointStates[0].joint.node, parents: graph.parents)
                result.append(SpringChainState(
                    springIndex: springIdx,
                    springName: spring.name,
                    centerNode: spring.center,
                    colliderIndices: colliderIndices,
                    rootDepth: rootDepth,
                    joints: jointStates
                ))
            }
        }
        // Sort chains by ancestor depth so parent chains always simulate before child chains
        return result.sorted { $0.rootDepth < $1.rootDepth }
    }
}
