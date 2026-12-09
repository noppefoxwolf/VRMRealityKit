import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("VRMGeometryHelpers Tests")
struct VRMGeometryHelpersTests {
    @Test("triangulate handles triangles, triangleStrip, triangleFan, and unsupported modes")
    func testTriangulate() {
        #expect(VRMGeometryHelpers.triangulate(indices: [0, 1, 2, 2, 1, 3], mode: .triangles) == [0, 1, 2, 2, 1, 3])
        #expect(VRMGeometryHelpers.triangulate(indices: [0, 1, 2, 3], mode: .triangleStrip) == [0, 1, 2, 2, 1, 3])
        #expect(VRMGeometryHelpers.triangulate(indices: [0, 1, 2, 3], mode: .triangleFan) == [0, 1, 2, 0, 2, 3])
        #expect(VRMGeometryHelpers.triangulate(indices: [0, 1], mode: .triangleStrip).isEmpty)
        #expect(VRMGeometryHelpers.triangulate(indices: [0, 1], mode: .triangleFan).isEmpty)
        #expect(VRMGeometryHelpers.triangulate(indices: [0, 1, 2], mode: .lines).isEmpty)
    }

    @Test("computeVertexNormals computes unit face-weighted normals and falls back to +Y for degenerate triangles")
    func testComputeVertexNormals() {
        let positions: [SIMD3<Float>] = [
            SIMD3<Float>(0, 0, 0),
            SIMD3<Float>(1, 0, 0),
            SIMD3<Float>(0, 1, 0),
        ]
        let normals = VRMGeometryHelpers.computeVertexNormals(positions: positions, indices: [0, 1, 2])
        #expect(normals.count == 3)
        for n in normals {
            #expect(abs(n.x) < 1e-5)
            #expect(abs(n.y) < 1e-5)
            #expect(abs(n.z - 1.0) < 1e-5)
        }

        let degenerate = VRMGeometryHelpers.computeVertexNormals(
            positions: [SIMD3<Float>(0, 0, 0), SIMD3<Float>(0, 0, 0), SIMD3<Float>(0, 0, 0)],
            indices: [0, 1, 2]
        )
        #expect(degenerate == Array(repeating: SIMD3<Float>(0, 1, 0), count: 3))
    }

    @Test("computeTangents and orthogonalTangentFallback produce orthonormal TBN basis")
    func testComputeTangentsAndFallback() {
        let positions: [SIMD3<Float>] = [
            SIMD3<Float>(0, 0, 0),
            SIMD3<Float>(1, 0, 0),
            SIMD3<Float>(0, 1, 0),
        ]
        let normals = Array(repeating: SIMD3<Float>(0, 0, 1), count: 3)
        let uvs: [SIMD2<Float>] = [
            SIMD2<Float>(0, 0),
            SIMD2<Float>(1, 0),
            SIMD2<Float>(0, 1),
        ]
        let (tangents, bitangents) = VRMGeometryHelpers.computeTangents(
            positions: positions,
            normals: normals,
            uvs: uvs,
            indices: [0, 1, 2]
        )
        #expect(tangents.count == 3)
        #expect(bitangents.count == 3)
        for i in 0..<3 {
            #expect(abs(vrmDot(tangents[i], normals[i])) < 1e-5)
            #expect(abs(vrmDot(bitangents[i], normals[i])) < 1e-5)
            #expect(abs(vrmLength(tangents[i]) - 1.0) < 1e-5)
            #expect(abs(vrmLength(bitangents[i]) - 1.0) < 1e-5)
            #expect(abs(tangents[i].x - 1.0) < 1e-5)
            #expect(abs(bitangents[i].y - 1.0) < 1e-5)
        }

        let fbX = VRMGeometryHelpers.orthogonalTangentFallback(for: SIMD3<Float>(1, 0, 0))
        #expect(abs(vrmDot(fbX, SIMD3<Float>(1, 0, 0))) < 1e-5)
        #expect(abs(vrmLength(fbX) - 1.0) < 1e-5)
    }

    @Test("wrapUV handles CLAMP_TO_EDGE, MIRRORED_REPEAT, and REPEAT")
    func testWrapUV() {
        #expect(VRMGeometryHelpers.wrapUV(-0.5, mode: 33071) == 0.0)
        #expect(VRMGeometryHelpers.wrapUV(1.5, mode: 33071) == 1.0)
        #expect(abs(VRMGeometryHelpers.wrapUV(0.25, mode: 33648) - 0.25) < 1e-5)
        #expect(abs(VRMGeometryHelpers.wrapUV(1.25, mode: 33648) - 0.75) < 1e-5)
        #expect(abs(VRMGeometryHelpers.wrapUV(1.25, mode: 10497) - 0.25) < 1e-5)
        #expect(abs(VRMGeometryHelpers.wrapUV(-0.25, mode: 10497) - 0.75) < 1e-5)
    }
}
