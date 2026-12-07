import Foundation

/// Evaluates `VRMC_node_constraint-1.0` (`roll`, `aim`, `rotation`) in topologically sorted dependency order.
public struct VRMNodeConstraintRuntime: Sendable {
    public let orderedConstraints: [VRMNodeConstraint]

    public init(constraints: [VRMNodeConstraint]) throws {
        self.orderedConstraints = try Self.topologicalSort(constraints)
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
                let dstWorldPos = graph.worldPosition(of: dst)
                let srcWorldPos = graph.worldPosition(of: src)
                let toVec = srcWorldPos - dstWorldPos
                guard vrmLengthSquared(toVec) > 1e-10 else { continue }
                let dstParentWorldRot = graph.parentWorldRotation(of: dst)
                let fromVec = (dstParentWorldRot * dstRest).act(axis.vector)
                let fromTo = VRMQuaternion(from: fromVec, to: vrmNormalize(toVec))
                let fullLocal = (dstParentWorldRot.inverse * fromTo * dstParentWorldRot * dstRest).normalized
                targetLocalRot = VRMQuaternion.slerp(dstRest, fullLocal, t: weight)
            }

            graph.localTransforms[dst].rotation = targetLocalRot
            graph.updateWorldTransforms()
        }
    }

    private static func topologicalSort(_ constraints: [VRMNodeConstraint]) throws -> [VRMNodeConstraint] {
        var byDst: [Int: VRMNodeConstraint] = [:]
        for c in constraints {
            if c.destinationNode == c.kind.sourceNode {
                throw VRMError.cyclicNodeConstraint([c.destinationNode])
            }
            byDst[c.destinationNode] = c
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
            let src = c.kind.sourceNode
            if byDst[src] != nil {
                try visit(src, path: path + [dst])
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
