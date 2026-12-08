import Foundation

/// Evaluates `VRMC_node_constraint-1.0` (`roll`, `aim`, `rotation`) in topologically sorted dependency order.
public struct VRMNodeConstraintRuntime: Sendable {
    public let orderedConstraints: [VRMNodeConstraint]

    public init(
        constraints: [VRMNodeConstraint],
        nodeParents: [Int?]? = nil
    ) throws {
        self.orderedConstraints = try Self.topologicalSort(constraints, nodeParents: nodeParents)
    }

    public func apply(to graph: inout VRMNodeGraph) {
        guard !orderedConstraints.isEmpty else { return }

        for constraint in orderedConstraints {
            let dst = constraint.destinationNode
            let src = constraint.kind.sourceNode
            guard dst >= 0, dst < graph.nodeCount, src >= 0, src < graph.nodeCount else { continue }

            let dstRest = graph.restTransforms[dst].rotation
            let srcRest = graph.restTransforms[src].rotation
            let srcCurr = graph.localTransforms[src].rotation

            let targetLocalRot: VRMQuaternion
            switch constraint.kind {
            case .rotation(_, let weight):
                let srcDelta = (srcRest.inverse * srcCurr).normalized
                let fullTarget = (dstRest * srcDelta).normalized
                targetLocalRot = VRMQuaternion.slerp(dstRest, fullTarget, t: weight)

            case .roll(_, let axis, let weight):
                let deltaSrc = (srcRest.inverse * srcCurr).normalized
                let deltaInParent = (srcRest * deltaSrc * srcRest.inverse).normalized
                let deltaInDst = (dstRest.inverse * deltaInParent * dstRest).normalized
                let axisVec = axis.vector
                let toVec = deltaInDst.act(axisVec)
                let swing = VRMQuaternion(from: axisVec, to: toVec)
                let twist = (swing.inverse * deltaInDst).normalized
                let fullTarget = (dstRest * twist).normalized
                targetLocalRot = VRMQuaternion.slerp(dstRest, fullTarget, t: weight)

            case .aim(_, let axis, let weight):
                // Evaluate in VRM Model Space (independent of modelRootTransform non-uniform scale or reflection)
                let dstModelPos = graph.modelMatrices[dst].transformPoint(.zero)
                let srcModelPos = graph.modelMatrices[src].transformPoint(.zero)
                let toVec = srcModelPos - dstModelPos
                guard vrmLengthSquared(toVec) > 1e-10 else { continue }
                let dstParentModelRot: VRMQuaternion
                if let parent = graph.parents[dst], parent >= 0, parent < graph.nodeCount {
                    dstParentModelRot = graph.modelMatrices[parent].decomposedTransform().rotation.normalized
                } else {
                    dstParentModelRot = .identity
                }
                let fromVec = (dstParentModelRot * dstRest).act(axis.vector)
                let fromTo = VRMQuaternion(from: fromVec, to: vrmNormalize(toVec))
                let fullLocal = (dstParentModelRot.inverse * fromTo * dstParentModelRot * dstRest).normalized
                targetLocalRot = VRMQuaternion.slerp(dstRest, fullLocal, t: weight)
            }

            graph.localTransforms[dst].rotation = targetLocalRot
            graph.updateWorldTransforms(from: dst)
        }
    }

    private static func topologicalSort(
        _ constraints: [VRMNodeConstraint],
        nodeParents: [Int?]?
    ) throws -> [VRMNodeConstraint] {
        var byDst: [Int: VRMNodeConstraint] = [:]
        for c in constraints {
            if c.destinationNode == c.kind.sourceNode {
                throw VRMError.cyclicNodeConstraint([c.destinationNode])
            }
            byDst[c.destinationNode] = c
        }

        // Collect all constrained nodes that `c` depends on (direct source + constrained ancestors in node hierarchy)
        func dependencies(of c: VRMNodeConstraint) -> [Int] {
            var deps: [Int] = []
            var seen = Set<Int>()

            func appendIfConstrained(_ node: Int) {
                if byDst[node] != nil, seen.insert(node).inserted {
                    deps.append(node)
                }
            }

            let src = c.kind.sourceNode
            appendIfConstrained(src)

            if let parents = nodeParents {
                // Walk ancestors of src: if an ancestor is constrained, it affects src's world/model transform
                var curr = src
                var steps = 0
                while curr >= 0, curr < parents.count, let parent = parents[curr], steps < parents.count {
                    appendIfConstrained(parent)
                    curr = parent
                    steps += 1
                }
                // For .aim, walk ancestors of dst too so dst's parent model transform is up to date
                if case .aim = c.kind {
                    var dstCurr = c.destinationNode
                    var dstSteps = 0
                    while dstCurr >= 0, dstCurr < parents.count, let parent = parents[dstCurr], dstSteps < parents.count {
                        appendIfConstrained(parent)
                        dstCurr = parent
                        dstSteps += 1
                    }
                }
            }
            return deps
        }

        // State: 0 = unvisited, 1 = visiting, 2 = visited
        var state: [Int: Int] = [:]
        var result: [VRMNodeConstraint] = []

        func visit(_ dst: Int, path: [Int]) throws {
            guard let c = byDst[dst] else { return }
            let st = state[dst] ?? 0
            if st == 2 { return }
            if st == 1 {
                throw VRMError.cyclicNodeConstraint(path + [dst])
            }
            state[dst] = 1
            for dep in dependencies(of: c) {
                if dep == dst {
                    throw VRMError.cyclicNodeConstraint(path + [dst, dep])
                }
                try visit(dep, path: path + [dst])
            }
            state[dst] = 2
            result.append(c)
        }

        for c in constraints {
            try visit(c.destinationNode, path: [])
        }
        return result
    }
}
