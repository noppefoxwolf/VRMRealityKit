import Foundation
import VRMGLTF
#if canImport(simd)
import simd
#endif

/// RealityKit-independent pure geometry helpers for primitive triangulation,
/// vertex normal/tangent calculation, and glTF sampler UV wrapping.
public enum VRMGeometryHelpers: Sendable {
    public static func triangulate(indices: [UInt32], mode: GLTFPrimitiveMode) -> [UInt32] {
        switch mode {
        case .triangles:
            return indices
        case .triangleStrip:
            guard indices.count >= 3 else { return [] }
            var out: [UInt32] = []
            out.reserveCapacity((indices.count - 2) * 3)
            for i in 0..<(indices.count - 2) {
                if i % 2 == 0 {
                    out.append(indices[i])
                    out.append(indices[i + 1])
                    out.append(indices[i + 2])
                } else {
                    out.append(indices[i + 1])
                    out.append(indices[i])
                    out.append(indices[i + 2])
                }
            }
            return out
        case .triangleFan:
            guard indices.count >= 3 else { return [] }
            var out: [UInt32] = []
            out.reserveCapacity((indices.count - 2) * 3)
            let root = indices[0]
            for i in 1..<(indices.count - 1) {
                out.append(root)
                out.append(indices[i])
                out.append(indices[i + 1])
            }
            return out
        default:
            return []
        }
    }

    public static func computeVertexNormals(positions: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        var accum = [SIMD3<Float>](repeating: .zero, count: positions.count)
        let triCount = indices.count / 3
        for t in 0..<triCount {
            let i0 = Int(indices[t * 3])
            let i1 = Int(indices[t * 3 + 1])
            let i2 = Int(indices[t * 3 + 2])
            guard i0 < positions.count, i1 < positions.count, i2 < positions.count else { continue }
            let e1 = positions[i1] - positions[i0]
            let e2 = positions[i2] - positions[i0]
            let faceNormal = vrmCross(e1, e2)
            accum[i0] += faceNormal
            accum[i1] += faceNormal
            accum[i2] += faceNormal
        }
        return accum.map { vrmNormalize($0, fallback: SIMD3<Float>(0, 1, 0)) }
    }

    public static func computeTangents(
        positions: [SIMD3<Float>],
        normals: [SIMD3<Float>],
        uvs: [SIMD2<Float>],
        indices: [UInt32]
    ) -> (tangents: [SIMD3<Float>], bitangents: [SIMD3<Float>]) {
        var tan1 = [SIMD3<Float>](repeating: .zero, count: positions.count)
        var tan2 = [SIMD3<Float>](repeating: .zero, count: positions.count)
        let triCount = indices.count / 3
        for t in 0..<triCount {
            let i0 = Int(indices[t * 3])
            let i1 = Int(indices[t * 3 + 1])
            let i2 = Int(indices[t * 3 + 2])
            guard i0 < positions.count, i1 < positions.count, i2 < positions.count,
                  i0 < uvs.count, i1 < uvs.count, i2 < uvs.count else { continue }
            let p0 = positions[i0], p1 = positions[i1], p2 = positions[i2]
            let w0 = uvs[i0], w1 = uvs[i1], w2 = uvs[i2]
            let x1 = p1.x - p0.x, x2 = p2.x - p0.x
            let y1 = p1.y - p0.y, y2 = p2.y - p0.y
            let z1 = p1.z - p0.z, z2 = p2.z - p0.z
            let s1 = w1.x - w0.x, s2 = w2.x - w0.x
            let t1 = w1.y - w0.y, t2 = w2.y - w0.y
            let denom = s1 * t2 - s2 * t1
            guard abs(denom) > 1e-8 else { continue }
            let r = 1.0 / denom
            let sdir = SIMD3<Float>((t2 * x1 - t1 * x2) * r, (t2 * y1 - t1 * y2) * r, (t2 * z1 - t1 * z2) * r)
            let tdir = SIMD3<Float>((s1 * x2 - s2 * x1) * r, (s1 * y2 - s2 * y1) * r, (s1 * z2 - s2 * z1) * r)
            tan1[i0] += sdir; tan1[i1] += sdir; tan1[i2] += sdir
            tan2[i0] += tdir; tan2[i1] += tdir; tan2[i2] += tdir
        }

        var tangents: [SIMD3<Float>] = []
        var bitangents: [SIMD3<Float>] = []
        tangents.reserveCapacity(positions.count)
        bitangents.reserveCapacity(positions.count)
        for v in 0..<positions.count {
            let n = v < normals.count ? normals[v] : SIMD3<Float>(0, 1, 0)
            let t = tan1[v]
            let fallbackT = orthogonalTangentFallback(for: n)
            let orthoT = vrmNormalize(t - n * vrmDot(n, t), fallback: fallbackT)
            let handedness: Float = vrmDot(vrmCross(n, orthoT), tan2[v]) < 0 ? -1.0 : 1.0
            let b = vrmNormalize(vrmCross(n, orthoT) * handedness, fallback: vrmNormalize(vrmCross(n, fallbackT)))
            tangents.append(orthoT)
            bitangents.append(b)
        }
        return (tangents, bitangents)
    }

    public static func orthogonalTangentFallback(for n: SIMD3<Float>) -> SIMD3<Float> {
        let axis = abs(n.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
        return vrmNormalize(vrmCross(axis, n), fallback: SIMD3<Float>(1, 0, 0))
    }

    public static func wrapUV(_ c: Float, mode: Int) -> Float {
        switch mode {
        case 33071: // CLAMP_TO_EDGE
            return min(max(c, 0.0), 1.0)
        case 33648: // MIRRORED_REPEAT
            let tile = floor(c)
            let frac = c - tile
            let isOdd = Int(tile) & 1 != 0
            return isOdd ? (1.0 - frac) : frac
        default: // REPEAT
            if c >= 0.0 && c <= 1.0 {
                return c
            }
            return c - floor(c)
        }
    }
}
