import Foundation
import VRMGLTF

/// Pure-Swift hierarchical scene graph maintaining rest poses, current local transforms,
/// and forward-kinematic world transforms for all glTF nodes in a VRM model.
public struct VRMNodeGraph: Sendable {
    public let restTransforms: [VRMTransform]
    public var localTransforms: [VRMTransform]
    public let parents: [Int?]
    public let children: [[Int]]
    public private(set) var modelMatrices: [VRMMatrix4x4]
    public private(set) var worldMatrices: [VRMMatrix4x4]
    public private(set) var worldRotations: [VRMQuaternion]
    /// Model-root world transform (separating VRM Model Space from Scene World Space).
    public var modelRootTransform: VRMTransform = .identity

    private let topologicalOrder: [Int]
    private var subtreeStack: [Int] = []

    public var nodeCount: Int { restTransforms.count }

    public init(
        restTransforms: [VRMTransform],
        parents: [Int?],
        children: [[Int]]
    ) {
        self.restTransforms = restTransforms
        self.localTransforms = restTransforms
        self.parents = parents
        self.children = children
        self.modelMatrices = Array(repeating: .identity, count: restTransforms.count)
        self.worldMatrices = Array(repeating: .identity, count: restTransforms.count)
        self.worldRotations = Array(repeating: .identity, count: restTransforms.count)
        self.topologicalOrder = Self.computeTopologicalOrder(count: restTransforms.count, parents: parents, children: children)
        updateWorldTransforms()
    }

    /// Builds a `VRMNodeGraph` from a raw `GLTFDocument`, optionally converting VRM 0.x (-Z forward) transforms to VRM 1.0 (+Z forward).
    public init(gltf: GLTFDocument, convertVRM0: Bool = false) {
        let nodes = gltf.nodes
        var rest: [VRMTransform] = []
        rest.reserveCapacity(nodes.count)
        var parents = [Int?](repeating: nil, count: nodes.count)
        var children = [[Int]](repeating: [], count: nodes.count)

        for (index, node) in nodes.enumerated() {
            var transform: VRMTransform
            if let mat = node.matrix, mat.count == 16 {
                transform = VRMMatrix4x4(columnMajor: mat).decomposedTransform()
            } else {
                let t = node.translation.flatMap { $0.count >= 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil } ?? .zero
                let r = node.rotation.map { VRMQuaternion(array: $0).normalized } ?? .identity
                let s = node.scale.flatMap { $0.count >= 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil } ?? SIMD3<Float>(1, 1, 1)
                transform = VRMTransform(translation: t, rotation: r, scale: s)
            }
            if convertVRM0 {
                transform = VRMCoordinateConverter.convertVRM0TransformToVRM1(transform)
            }
            rest.append(transform)

            for child in node.children where child >= 0 && child < nodes.count {
                parents[child] = index
                children[index].append(child)
            }
        }

        self.init(restTransforms: rest, parents: parents, children: children)
    }

    /// Builds a `VRMNodeGraph` from a normalized `VRMDocument` (applying VRM 0.x coordinate conversion if needed).
    public init(document: VRMDocument) {
        self.init(gltf: document.gltf, convertVRM0: document.requiresVRM0CoordinateConversion)
    }

    public mutating func resetToRestPose() {
        localTransforms = restTransforms
        updateWorldTransforms()
    }

    public mutating func updateWorldTransforms() {
        let rootMatrix = VRMMatrix4x4(transform: modelRootTransform)
        let rootRot = modelRootTransform.rotation.normalized

        for idx in topologicalOrder {
            let local = localTransforms[idx]
            let localMat = VRMMatrix4x4(transform: local)
            if let parent = parents[idx] {
                modelMatrices[idx] = modelMatrices[parent] * localMat
                worldMatrices[idx] = worldMatrices[parent] * localMat
                worldRotations[idx] = (worldRotations[parent] * local.rotation).normalized
            } else {
                modelMatrices[idx] = localMat
                worldMatrices[idx] = rootMatrix * localMat
                worldRotations[idx] = (rootRot * local.rotation).normalized
            }
        }
    }

    /// Updates `modelMatrices`, `worldMatrices`, and `worldRotations` only for the subtree rooted at `rootNodeIndex`.
    public mutating func updateWorldTransforms(from rootNodeIndex: Int) {
        guard rootNodeIndex >= 0, rootNodeIndex < nodeCount else { return }
        let rootMatrix = VRMMatrix4x4(transform: modelRootTransform)
        let rootRot = modelRootTransform.rotation.normalized

        subtreeStack.removeAll(keepingCapacity: true)
        subtreeStack.append(rootNodeIndex)
        while let idx = subtreeStack.popLast() {
            let local = localTransforms[idx]
            let localMat = VRMMatrix4x4(transform: local)
            if let parent = parents[idx] {
                modelMatrices[idx] = modelMatrices[parent] * localMat
                worldMatrices[idx] = worldMatrices[parent] * localMat
                worldRotations[idx] = (worldRotations[parent] * local.rotation).normalized
            } else {
                modelMatrices[idx] = localMat
                worldMatrices[idx] = rootMatrix * localMat
                worldRotations[idx] = (rootRot * local.rotation).normalized
            }
            for child in children[idx].reversed() {
                subtreeStack.append(child)
            }
        }
    }

    /// Computes the transform of `nodeIndex` relative to `parentNodeIndex` in model space.
    ///
    /// - When `parentNodeIndex` is `nil`, returns the model-space transform of `nodeIndex`.
    /// - When `parentNodeIndex` is the direct glTF parent of `nodeIndex`, returns `localTransforms[nodeIndex]` directly.
    /// - When non-joint intermediate nodes exist between `parentNodeIndex` and `nodeIndex`, computes
    ///   `modelMatrices[parentNodeIndex].inverse * modelMatrices[nodeIndex]`.
    public func relativeTransform(of nodeIndex: Int, relativeTo parentNodeIndex: Int?) -> VRMTransform {
        guard let parentNodeIndex else {
            return modelMatrices[nodeIndex].decomposedTransform()
        }
        if parents[nodeIndex] == parentNodeIndex {
            return localTransforms[nodeIndex]
        }
        return (modelMatrices[parentNodeIndex].inverse * modelMatrices[nodeIndex]).decomposedTransform()
    }

    public func worldPosition(of nodeIndex: Int) -> SIMD3<Float> {
        let c3 = worldMatrices[nodeIndex].c3
        return SIMD3<Float>(c3.x, c3.y, c3.z)
    }

    public func worldRotation(of nodeIndex: Int) -> VRMQuaternion {
        worldRotations[nodeIndex]
    }

    public func parentWorldRotation(of nodeIndex: Int) -> VRMQuaternion {
        if let p = parents[nodeIndex] {
            return worldRotations[p]
        }
        return modelRootTransform.rotation.normalized
    }

    public func parentWorldMatrix(of nodeIndex: Int) -> VRMMatrix4x4 {
        if let p = parents[nodeIndex] {
            return worldMatrices[p]
        }
        return VRMMatrix4x4(transform: modelRootTransform)
    }

    private static func computeTopologicalOrder(count: Int, parents: [Int?], children: [[Int]]) -> [Int] {
        var order: [Int] = []
        order.reserveCapacity(count)
        var visited = [Bool](repeating: false, count: count)
        var stack: [Int] = []

        for i in 0..<count where parents[i] == nil {
            stack.append(i)
        }
        while !stack.isEmpty {
            let curr = stack.removeLast()
            if visited[curr] { continue }
            visited[curr] = true
            order.append(curr)
            for c in children[curr].reversed() {
                stack.append(c)
            }
        }
        for i in 0..<count where !visited[i] {
            order.append(i)
        }
        return order
    }
}
