import Foundation

public extension VRMFirstPerson {
    /// Returns the effective `VRMFirstPersonType` for `nodeIndex`.
    ///
    /// Per the VRM 1.0 specification, any mesh node without an explicit entry in `meshAnnotations`
    /// (including models without a `firstPerson` block) defaults to `.auto`.
    func effectiveType(for nodeIndex: Int) -> VRMFirstPersonType {
        meshAnnotations.first(where: { $0.node == nodeIndex })?.type ?? .auto
    }
}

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

    /// Splits triangle `indices` into `bodyIndices` and `headIndices` based on per-vertex skin weights
    /// (supporting both 4-influence `JOINTS_0`/`WEIGHTS_0` and optional 8-influence `JOINTS_1`/`WEIGHTS_1`).
    public static func splitTriangles(
        indices: [UInt32],
        jointIndices: [SIMD4<UInt16>],
        jointWeights: [SIMD4<Float>],
        secondaryJointIndices: [SIMD4<UInt16>]? = nil,
        secondaryJointWeights: [SIMD4<Float>]? = nil,
        skinJoints: [Int],
        headDescendantNodes: Set<Int>,
        weightThreshold: Float = 1e-4
    ) -> VRMFirstPersonSplitResult {
        var headSkinJoints = Set<UInt16>()
        for (jointIdx, nodeIdx) in skinJoints.enumerated() where headDescendantNodes.contains(nodeIdx) {
            headSkinJoints.insert(UInt16(clamping: jointIdx))
        }

        let vertexCount = min(jointIndices.count, jointWeights.count)
        let hasSecondary: Bool
        if let j1 = secondaryJointIndices, let w1 = secondaryJointWeights,
           j1.count >= vertexCount, w1.count >= vertexCount {
            hasSecondary = true
        } else {
            hasSecondary = false
        }

        var isHeadVertex = [Bool](repeating: false, count: vertexCount)
        for v in 0..<vertexCount {
            let j = jointIndices[v]
            let w = jointWeights[v]
            if (w.x > weightThreshold && headSkinJoints.contains(j.x))
                || (w.y > weightThreshold && headSkinJoints.contains(j.y))
                || (w.z > weightThreshold && headSkinJoints.contains(j.z))
                || (w.w > weightThreshold && headSkinJoints.contains(j.w)) {
                isHeadVertex[v] = true
                continue
            }
            if hasSecondary, let j1Arr = secondaryJointIndices, let w1Arr = secondaryJointWeights {
                let j1 = j1Arr[v]
                let w1 = w1Arr[v]
                if (w1.x > weightThreshold && headSkinJoints.contains(j1.x))
                    || (w1.y > weightThreshold && headSkinJoints.contains(j1.y))
                    || (w1.z > weightThreshold && headSkinJoints.contains(j1.z))
                    || (w1.w > weightThreshold && headSkinJoints.contains(j1.w)) {
                    isHeadVertex[v] = true
                }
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
