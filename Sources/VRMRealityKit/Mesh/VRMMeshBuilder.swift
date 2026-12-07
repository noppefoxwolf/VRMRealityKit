#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore
import VRMGLTF

/// Result of building a glTF mesh node for RealityKit.
@MainActor
public struct VRMBuiltMesh {
    public let meshResource: MeshResource
    public let materials: [any Material]
    public let outlineMaterials: [(any Material)?]
    public let skeletonID: String?
    public let jointNodeIndices: [Int]
    public let morphTargetNames: [String]
}

/// Converts glTF 2.0 meshes, skins, and morph targets inside a `VRMDocument` into
/// RealityKit `MeshResource`s with GPU skinning and BlendShape support.
@MainActor
public enum VRMMeshBuilder {
    public static func buildMesh(
        meshIndex: Int,
        skinIndex: Int?,
        document: VRMDocument,
        builtMaterials: [VRMBuiltMaterial]
    ) throws -> VRMBuiltMesh {
        let gltfMesh = document.gltf.meshes[meshIndex]
        let reader = document.bufferReader
        let convertVRM0 = document.requiresVRM0CoordinateConversion

        var contents = MeshResource.Contents()
        var parts: [MeshResource.Part] = []
        var surfaceMaterials: [any Material] = []
        var outlineMaterials: [(any Material)?] = []
        var skeletonID: String?
        var jointNodeIndices: [Int] = []

        // Build Skeleton if this node is skinned
        if let skinIdx = skinIndex, skinIdx >= 0, skinIdx < document.gltf.skins.count {
            let skin = document.gltf.skins[skinIdx]
            let skelID = "vrm_skeleton_\(skinIdx)"
            let skeleton = try buildSkeleton(id: skelID, skin: skin, document: document, reader: reader)
            contents.skeletons = MeshResource.SkeletonCollection([skeleton])
            skeletonID = skelID
            jointNodeIndices = skin.joints
        }

        // Collect morph target names
        let maxTargets = gltfMesh.primitives.map { $0.targets.count }.max() ?? 0
        let morphTargetNames: [String] = (0..<maxTargets).map { idx in
            if idx < gltfMesh.targetNames.count {
                return gltfMesh.targetNames[idx]
            }
            return "morph_\(idx)"
        }

        for (primIndex, prim) in gltfMesh.primitives.enumerated() {
            guard prim.mode == .triangles,
                  let posAccessor = prim.attributes["POSITION"] else {
                continue
            }

            var positions = try reader.readVec3(accessorIndex: posAccessor)
            if convertVRM0 {
                positions = positions.map { VRMCoordinateConverter.convertVRM0PositionToVRM1($0) }
            }

            var normals: [SIMD3<Float>]?
            if let normAccessor = prim.attributes["NORMAL"] {
                var rawNormals = try reader.readVec3(accessorIndex: normAccessor)
                if convertVRM0 {
                    rawNormals = rawNormals.map { VRMCoordinateConverter.convertVRM0VectorToVRM1($0) }
                }
                normals = rawNormals
            }

            var uvs: [SIMD2<Float>]?
            if let uvAccessor = prim.attributes["TEXCOORD_0"] {
                uvs = try reader.readVec2(accessorIndex: uvAccessor)
            }

            let indices: [UInt32]
            if let idxAccessor = prim.indices {
                indices = try reader.readIndices(accessorIndex: idxAccessor)
            } else {
                indices = (0..<UInt32(positions.count)).map { $0 }
            }

            var part = MeshResource.Part(id: "prim_\(meshIndex)_\(primIndex)", materialIndex: surfaceMaterials.count)
            part.positions = MeshBuffers.Positions(positions)
            if let normals {
                part.normals = MeshBuffers.Normals(normals)
            }
            if let uvs {
                part.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
            }
            part.triangleIndices = MeshBuffers.TriangleIndices(indices)

            // Skinning joint influences (up to 4 influences per vertex)
            if skeletonID != nil,
               let jointsAcc = prim.attributes["JOINTS_0"],
               let weightsAcc = prim.attributes["WEIGHTS_0"] {
                let jointIndices = try reader.readJointIndices(accessorIndex: jointsAcc)
                let jointWeights = try reader.readVec4(accessorIndex: weightsAcc)
                var influences: [MeshJointInfluence] = []
                influences.reserveCapacity(positions.count * 4)

                for v in 0..<positions.count {
                    let j = jointIndices[v]
                    let w = jointWeights[v]
                    let sum = w.x + w.y + w.z + w.w
                    let invSum: Float = sum > 1e-6 ? (1.0 / sum) : 1.0
                    influences.append(MeshJointInfluence(jointIndex: Int(j.x), weight: w.x * invSum))
                    influences.append(MeshJointInfluence(jointIndex: Int(j.y), weight: w.y * invSum))
                    influences.append(MeshJointInfluence(jointIndex: Int(j.z), weight: w.z * invSum))
                    influences.append(MeshJointInfluence(jointIndex: Int(j.w), weight: w.w * invSum))
                }
                part.jointInfluences = MeshBuffers.JointInfluences(
                    influences: MeshBuffer(influences),
                    influencesPerVertex: 4
                )
            }

            // Morph Targets / BlendShapes
            if !prim.targets.isEmpty {
                var blendShapes: [MeshResource.BlendShape] = []
                for (tIdx, targetAttrs) in prim.targets.enumerated() {
                    let name = tIdx < morphTargetNames.count ? morphTargetNames[tIdx] : "morph_\(tIdx)"
                    var shape = MeshResource.BlendShape(id: name)
                    if let dPosAcc = targetAttrs["POSITION"] {
                        var deltaPos = try reader.readVec3(accessorIndex: dPosAcc)
                        if convertVRM0 {
                            deltaPos = deltaPos.map { VRMCoordinateConverter.convertVRM0PositionToVRM1($0) }
                        }
                        shape.positions = MeshBuffers.Positions(deltaPos)
                    }
                    if let dNormAcc = targetAttrs["NORMAL"] {
                        var deltaNorm = try reader.readVec3(accessorIndex: dNormAcc)
                        if convertVRM0 {
                            deltaNorm = deltaNorm.map { VRMCoordinateConverter.convertVRM0VectorToVRM1($0) }
                        }
                        shape.normals = MeshBuffers.Normals(deltaNorm)
                    }
                    blendShapes.append(shape)
                }
                part.blendShapes = MeshResource.BlendShapeCollection(blendShapes)
            }

            parts.append(part)

            if let matIdx = prim.material, matIdx >= 0, matIdx < builtMaterials.count {
                surfaceMaterials.append(builtMaterials[matIdx].surface)
                outlineMaterials.append(builtMaterials[matIdx].outline)
            } else {
                surfaceMaterials.append(SimpleMaterial())
                outlineMaterials.append(nil)
            }
        }

        let modelID = "mesh_\(meshIndex)"
        let model = MeshResource.Model(id: modelID, parts: parts)
        contents.models = MeshResource.ModelCollection([model])

        var instance = MeshResource.Instance(id: "inst_\(meshIndex)", model: modelID)
        if let skeletonID {
            instance.skeleton = skeletonID
        }
        contents.instances = MeshResource.InstanceCollection([instance])

        let meshResource = try MeshResource.generate(from: contents)
        return VRMBuiltMesh(
            meshResource: meshResource,
            materials: surfaceMaterials,
            outlineMaterials: outlineMaterials,
            skeletonID: skeletonID,
            jointNodeIndices: jointNodeIndices,
            morphTargetNames: morphTargetNames
        )
    }

    private static func buildSkeleton(
        id: String,
        skin: GLTFSkin,
        document: VRMDocument,
        reader: GLTFBufferReader
    ) throws -> MeshResource.Skeleton {
        let jointCount = skin.joints.count
        let graph = VRMNodeGraph(document: document)

        // Map glTF nodeIndex -> skeleton joint index
        var nodeToJoint: [Int: Int] = [:]
        for (jIdx, nodeIdx) in skin.joints.enumerated() {
            nodeToJoint[nodeIdx] = jIdx
        }

        var jointNames: [String] = []
        var parentIndices: [Int?] = []
        var restTransforms: [Transform] = []
        jointNames.reserveCapacity(jointCount)
        parentIndices.reserveCapacity(jointCount)
        restTransforms.reserveCapacity(jointCount)

        for (jIdx, nodeIdx) in skin.joints.enumerated() {
            let nodeName = document.gltf.nodes[nodeIdx].name ?? "joint_\(jIdx)"
            jointNames.append("\(nodeName)_\(nodeIdx)")

            if let parentNode = graph.parents[nodeIdx], let parentJoint = nodeToJoint[parentNode] {
                parentIndices.append(parentJoint)
            } else {
                parentIndices.append(nil)
            }

            let rest = graph.restTransforms[nodeIdx]
            restTransforms.append(Transform(
                scale: rest.scale,
                rotation: rest.rotation.simdQuat,
                translation: rest.translation
            ))
        }

        var inverseBindMatrices: [simd_float4x4]
        if let ibmAccessor = skin.inverseBindMatrices {
            let rawMatrices = try reader.readMat4(accessorIndex: ibmAccessor)
            inverseBindMatrices = rawMatrices.map { elements in
                var m = VRMMatrix4x4(columnMajor: elements)
                if document.requiresVRM0CoordinateConversion {
                    m = VRMCoordinateConverter.convertVRM0MatrixToVRM1(m)
                }
                return m.simdMatrix
            }
        } else {
            inverseBindMatrices = Array(repeating: matrix_identity_float4x4, count: jointCount)
        }

        var joints: [MeshResource.Skeleton.Joint] = []
        joints.reserveCapacity(jointCount)
        for i in 0..<jointCount {
            joints.append(MeshResource.Skeleton.Joint(
                name: jointNames[i],
                parentIndex: parentIndices[i],
                inverseBindPoseMatrix: inverseBindMatrices[i],
                restPoseTransform: restTransforms[i]
            ))
        }

        return MeshResource.Skeleton(id: id, joints: joints)
    }
}
#endif
