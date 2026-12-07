import Foundation

/// Result of splitting a skinned mesh primitive's triangle indices for VRM FirstPerson `.auto` mode.
public struct VRMFirstPersonSplitResult: Sendable, Equatable {
    /// Triangles NOT influenced by the head bone or its descendants (visible in both 1st & 3rd person).
    public let bodyIndices: [UInt32]
    /// Triangles influenced by the head bone or its descendants (hidden in 1st person, visible in 3rd person).
    public let headIndices: [UInt32]

    public var needsSplit: Bool {
        !bodyIndices.isEmpty && !headIndices.isEmpty
    }
}

/// UniVRM-compatible FirstPerson `.auto` mesh splitter.
/// Separates triangles influenced by the `head` humanoid bone (or any of its descendants)
/// from body triangles so the avatar's head does not obstruct the camera in first-person VR.
public enum VRMFirstPersonSplitter {
    /// Collects the `head` bone node index and all of its descendant node indices in `graph`.
    public static func collectHeadDescendantNodes(headNode: Int, graph: VRMNodeGraph) -> Set<Int> {
        guard headNode >= 0, headNode < graph.nodeCount else { return [] }
        var result = Set<Int>()
        var stack = [headNode]
        while let current = stack.popLast() {
            if result.insert(current).inserted {
                stack.append(contentsOf: graph.children[current])
            }
        }
        return result
    }

    /// Splits triangle `indices` into `bodyIndices` and `headIndices` based on per-vertex skin weights.
    public static func splitTriangles(
        indices: [UInt32],
        jointIndices: [SIMD4<UInt16>],
        jointWeights: [SIMD4<Float>],
        skinJoints: [Int],
        headDescendantNodes: Set<Int>,
        weightThreshold: Float = 1e-4
    ) -> VRMFirstPersonSplitResult {
        var headSkinJoints = Set<UInt16>()
        for (jointIdx, nodeIdx) in skinJoints.enumerated() where headDescendantNodes.contains(nodeIdx) {
            headSkinJoints.insert(UInt16(clamping: jointIdx))
        }

        let vertexCount = min(jointIndices.count, jointWeights.count)
        var isHeadVertex = [Bool](repeating: false, count: vertexCount)
        for v in 0..<vertexCount {
            let j = jointIndices[v]
            let w = jointWeights[v]
            if (w.x > weightThreshold && headSkinJoints.contains(j.x))
                || (w.y > weightThreshold && headSkinJoints.contains(j.y))
                || (w.z > weightThreshold && headSkinJoints.contains(j.z))
                || (w.w > weightThreshold && headSkinJoints.contains(j.w)) {
                isHeadVertex[v] = true
            }
        }

        var body: [UInt32] = []
        var head: [UInt32] = []
        let triCount = indices.count / 3
        body.reserveCapacity(indices.count)
        head.reserveCapacity(indices.count / 3)

        for t in 0..<triCount {
            let i0 = indices[t * 3]
            let i1 = indices[t * 3 + 1]
            let i2 = indices[t * 3 + 2]
            let v0Head = Int(i0) < vertexCount && isHeadVertex[Int(i0)]
            let v1Head = Int(i1) < vertexCount && isHeadVertex[Int(i1)]
            let v2Head = Int(i2) < vertexCount && isHeadVertex[Int(i2)]

            if v0Head || v1Head || v2Head {
                head.append(i0); head.append(i1); head.append(i2)
            } else {
                body.append(i0); body.append(i1); body.append(i2)
            }
        }

        return VRMFirstPersonSplitResult(bodyIndices: body, headIndices: head)
    }
}
