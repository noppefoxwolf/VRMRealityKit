import Foundation
#if canImport(simd)
import simd
#endif

// MARK: - Vector Helpers

@inlinable
public func vrmDot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z
}

@inlinable
public func vrmCross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3<Float>(
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    )
}

@inlinable
public func vrmLengthSquared(_ v: SIMD3<Float>) -> Float {
    vrmDot(v, v)
}

@inlinable
public func vrmLength(_ v: SIMD3<Float>) -> Float {
    sqrt(vrmLengthSquared(v))
}

@inlinable
public func vrmNormalize(_ v: SIMD3<Float>, fallback: SIMD3<Float> = SIMD3<Float>(0, 1, 0)) -> SIMD3<Float> {
    let lenSq = vrmLengthSquared(v)
    guard lenSq > 1e-12 else { return fallback }
    return v / sqrt(lenSq)
}

// MARK: - VRMQuaternion

/// Cross-platform unit quaternion (`x, y, z, w`) used throughout `VRMCore` so all
/// runtime math and physics can be tested identically on Linux and Apple platforms.
public struct VRMQuaternion: Sendable, Equatable, Hashable {
    public var x: Float
    public var y: Float
    public var z: Float
    public var w: Float

    public static let identity = VRMQuaternion(x: 0, y: 0, z: 0, w: 1)

    @inlinable
    public init(x: Float, y: Float, z: Float, w: Float) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    @inlinable
    public init(array: [Float]) {
        if array.count >= 4 {
            self.init(x: array[0], y: array[1], z: array[2], w: array[3])
        } else {
            self = .identity
        }
    }

    @inlinable
    public init(angle: Float, axis: SIMD3<Float>) {
        let n = vrmNormalize(axis)
        let half = angle * 0.5
        let s = sin(half)
        self.x = n.x * s
        self.y = n.y * s
        self.z = n.z * s
        self.w = cos(half)
    }

    /// Shortest-arc quaternion rotating normalized vector `from` to `to`.
    public init(from: SIMD3<Float>, to: SIMD3<Float>) {
        let f = vrmNormalize(from)
        let t = vrmNormalize(to)
        let d = vrmDot(f, t)
        if d >= 1.0 - 1e-6 {
            self = .identity
            return
        }
        if d <= -1.0 + 1e-6 {
            // Antiparallel: pick an orthogonal axis
            var ortho = vrmCross(SIMD3<Float>(1, 0, 0), f)
            if vrmLengthSquared(ortho) < 1e-6 {
                ortho = vrmCross(SIMD3<Float>(0, 1, 0), f)
            }
            self.init(angle: .pi, axis: vrmNormalize(ortho))
            return
        }
        let c = vrmCross(f, t)
        let s = sqrt((1.0 + d) * 2.0)
        let invS = 1.0 / s
        self = VRMQuaternion(x: c.x * invS, y: c.y * invS, z: c.z * invS, w: s * 0.5).normalized
    }

    /// Creates a quaternion from intrinsic YXZ Euler angles (yaw around Y, pitch around X, roll around Z) in radians.
    public init(eulerYXZ yaw: Float, pitch: Float, roll: Float = 0) {
        let qy = VRMQuaternion(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qx = VRMQuaternion(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
        let qz = VRMQuaternion(angle: roll, axis: SIMD3<Float>(0, 0, 1))
        self = (qy * qx * qz).normalized
    }

    @inlinable
    public var lengthSquared: Float {
        x * x + y * y + z * z + w * w
    }

    @inlinable
    public var normalized: VRMQuaternion {
        let lenSq = lengthSquared
        guard lenSq > 1e-12 else { return .identity }
        let inv = 1.0 / sqrt(lenSq)
        return VRMQuaternion(x: x * inv, y: y * inv, z: z * inv, w: w * inv)
    }

    @inlinable
    public var conjugate: VRMQuaternion {
        VRMQuaternion(x: -x, y: -y, z: -z, w: w)
    }

    @inlinable
    public var inverse: VRMQuaternion {
        let lenSq = lengthSquared
        guard lenSq > 1e-12 else { return .identity }
        let inv = 1.0 / lenSq
        return VRMQuaternion(x: -x * inv, y: -y * inv, z: -z * inv, w: w * inv)
    }

    @inlinable
    public static func * (lhs: VRMQuaternion, rhs: VRMQuaternion) -> VRMQuaternion {
        VRMQuaternion(
            x: lhs.w * rhs.x + lhs.x * rhs.w + lhs.y * rhs.z - lhs.z * rhs.y,
            y: lhs.w * rhs.y - lhs.x * rhs.z + lhs.y * rhs.w + lhs.z * rhs.x,
            z: lhs.w * rhs.z + lhs.x * rhs.y - lhs.y * rhs.x + lhs.z * rhs.w,
            w: lhs.w * rhs.w - lhs.x * rhs.x - lhs.y * rhs.y - lhs.z * rhs.z
        )
    }

    @inlinable
    public func act(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let qv = SIMD3<Float>(x, y, z)
        let t = 2.0 * vrmCross(qv, v)
        return v + w * t + vrmCross(qv, t)
    }

    public static func slerp(_ a: VRMQuaternion, _ b: VRMQuaternion, t: Float) -> VRMQuaternion {
        let clampedT = min(max(t, 0), 1)
        let qa = a.normalized
        var qb = b.normalized
        var dot = qa.x * qb.x + qa.y * qb.y + qa.z * qb.z + qa.w * qb.w
        if dot < 0 {
            qb = VRMQuaternion(x: -qb.x, y: -qb.y, z: -qb.z, w: -qb.w)
            dot = -dot
        }
        if dot > 0.9995 {
            return VRMQuaternion(
                x: qa.x + clampedT * (qb.x - qa.x),
                y: qa.y + clampedT * (qb.y - qa.y),
                z: qa.z + clampedT * (qb.z - qa.z),
                w: qa.w + clampedT * (qb.w - qa.w)
            ).normalized
        }
        let theta0 = acos(min(max(dot, -1), 1))
        let theta = theta0 * clampedT
        let sinTheta = sin(theta)
        let sinTheta0 = sin(theta0)
        let s0 = cos(theta) - dot * sinTheta / sinTheta0
        let s1 = sinTheta / sinTheta0
        return VRMQuaternion(
            x: s0 * qa.x + s1 * qb.x,
            y: s0 * qa.y + s1 * qb.y,
            z: s0 * qa.z + s1 * qb.z,
            w: s0 * qa.w + s1 * qb.w
        ).normalized
    }
}

// MARK: - VRMTransform

public struct VRMTransform: Sendable, Equatable {
    public var translation: SIMD3<Float>
    public var rotation: VRMQuaternion
    public var scale: SIMD3<Float>

    public static let identity = VRMTransform(
        translation: .zero,
        rotation: .identity,
        scale: SIMD3<Float>(1, 1, 1)
    )

    public init(
        translation: SIMD3<Float> = .zero,
        rotation: VRMQuaternion = .identity,
        scale: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
    ) {
        self.translation = translation
        self.rotation = rotation
        self.scale = scale
    }
}

// MARK: - VRMMatrix4x4 (Column-Major)

public struct VRMMatrix4x4: Sendable, Equatable {
    public var c0: SIMD4<Float>
    public var c1: SIMD4<Float>
    public var c2: SIMD4<Float>
    public var c3: SIMD4<Float>

    public static let identity = VRMMatrix4x4(
        c0: SIMD4<Float>(1, 0, 0, 0),
        c1: SIMD4<Float>(0, 1, 0, 0),
        c2: SIMD4<Float>(0, 0, 1, 0),
        c3: SIMD4<Float>(0, 0, 0, 1)
    )

    public init(c0: SIMD4<Float>, c1: SIMD4<Float>, c2: SIMD4<Float>, c3: SIMD4<Float>) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
        self.c3 = c3
    }

    public init(columnMajor elements: [Float]) {
        guard elements.count >= 16 else {
            self = .identity
            return
        }
        self.c0 = SIMD4<Float>(elements[0], elements[1], elements[2], elements[3])
        self.c1 = SIMD4<Float>(elements[4], elements[5], elements[6], elements[7])
        self.c2 = SIMD4<Float>(elements[8], elements[9], elements[10], elements[11])
        self.c3 = SIMD4<Float>(elements[12], elements[13], elements[14], elements[15])
    }

    public init(transform: VRMTransform) {
        let q = transform.rotation.normalized
        let xx = q.x * q.x, yy = q.y * q.y, zz = q.z * q.z
        let xy = q.x * q.y, xz = q.x * q.z, yz = q.y * q.z
        let wx = q.w * q.x, wy = q.w * q.y, wz = q.w * q.z
        let s = transform.scale

        c0 = SIMD4<Float>((1 - 2 * (yy + zz)) * s.x, (2 * (xy + wz)) * s.x, (2 * (xz - wy)) * s.x, 0)
        c1 = SIMD4<Float>((2 * (xy - wz)) * s.y, (1 - 2 * (xx + zz)) * s.y, (2 * (yz + wx)) * s.y, 0)
        c2 = SIMD4<Float>((2 * (xz + wy)) * s.z, (2 * (yz - wx)) * s.z, (1 - 2 * (xx + yy)) * s.z, 0)
        c3 = SIMD4<Float>(transform.translation.x, transform.translation.y, transform.translation.z, 1)
    }

    public var columnMajorArray: [Float] {
        [
            c0.x, c0.y, c0.z, c0.w,
            c1.x, c1.y, c1.z, c1.w,
            c2.x, c2.y, c2.z, c2.w,
            c3.x, c3.y, c3.z, c3.w,
        ]
    }

    public static func * (lhs: VRMMatrix4x4, rhs: VRMMatrix4x4) -> VRMMatrix4x4 {
        func mulCol(_ col: SIMD4<Float>) -> SIMD4<Float> {
            lhs.c0 * col.x + lhs.c1 * col.y + lhs.c2 * col.z + lhs.c3 * col.w
        }
        return VRMMatrix4x4(
            c0: mulCol(rhs.c0),
            c1: mulCol(rhs.c1),
            c2: mulCol(rhs.c2),
            c3: mulCol(rhs.c3)
        )
    }

    public func transformPoint(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let r = c0 * p.x + c1 * p.y + c2 * p.z + c3
        return SIMD3<Float>(r.x, r.y, r.z)
    }

    public func transformDirection(_ d: SIMD3<Float>) -> SIMD3<Float> {
        let r = c0 * d.x + c1 * d.y + c2 * d.z
        return SIMD3<Float>(r.x, r.y, r.z)
    }

    /// Computes the inverse of an affine 4x4 transformation matrix (returns `.identity` if singular).
    public var inverse: VRMMatrix4x4 {
        let a = SIMD3<Float>(c0.x, c0.y, c0.z)
        let b = SIMD3<Float>(c1.x, c1.y, c1.z)
        let c = SIMD3<Float>(c2.x, c2.y, c2.z)
        let t = SIMD3<Float>(c3.x, c3.y, c3.z)

        let r0 = vrmCross(b, c)
        let r1 = vrmCross(c, a)
        let r2 = vrmCross(a, b)
        let det = vrmDot(a, r0)
        guard abs(det) > 1e-12 else { return .identity }
        let invDet = 1.0 / det

        // Rows of M3^-1 are r0*invDet, r1*invDet, r2*invDet -> transpose into columns
        let invC0 = SIMD3<Float>(r0.x * invDet, r1.x * invDet, r2.x * invDet)
        let invC1 = SIMD3<Float>(r0.y * invDet, r1.y * invDet, r2.y * invDet)
        let invC2 = SIMD3<Float>(r0.z * invDet, r1.z * invDet, r2.z * invDet)
        let invT = -(invC0 * t.x + invC1 * t.y + invC2 * t.z)

        return VRMMatrix4x4(
            c0: SIMD4<Float>(invC0.x, invC0.y, invC0.z, 0),
            c1: SIMD4<Float>(invC1.x, invC1.y, invC1.z, 0),
            c2: SIMD4<Float>(invC2.x, invC2.y, invC2.z, 0),
            c3: SIMD4<Float>(invT.x, invT.y, invT.z, 1)
        )
    }

    /// Transforms a surface normal using the inverse-transpose of the upper-left 3x3 matrix.
    public func transformNormal(_ n: SIMD3<Float>) -> SIMD3<Float> {
        let a = SIMD3<Float>(c0.x, c0.y, c0.z)
        let b = SIMD3<Float>(c1.x, c1.y, c1.z)
        let c = SIMD3<Float>(c2.x, c2.y, c2.z)
        let r0 = vrmCross(b, c)
        let r1 = vrmCross(c, a)
        let r2 = vrmCross(a, b)
        let det = vrmDot(a, r0)
        guard abs(det) > 1e-12 else { return vrmNormalize(transformDirection(n)) }
        let invDet = 1.0 / det
        // Inverse-transpose columns are r0*invDet, r1*invDet, r2*invDet
        let transformed = (r0 * n.x + r1 * n.y + r2 * n.z) * invDet
        return vrmNormalize(transformed)
    }

    /// Decomposes an affine TRS matrix into translation, rotation, and scale.
    public func decomposedTransform() -> VRMTransform {
        let t = SIMD3<Float>(c3.x, c3.y, c3.z)
        var col0 = SIMD3<Float>(c0.x, c0.y, c0.z)
        var col1 = SIMD3<Float>(c1.x, c1.y, c1.z)
        var col2 = SIMD3<Float>(c2.x, c2.y, c2.z)

        var sx = vrmLength(col0)
        let sy = vrmLength(col1)
        let sz = vrmLength(col2)

        // Check negative determinant (reflection)
        let det = vrmDot(col0, vrmCross(col1, col2))
        if det < 0 {
            sx = -sx
        }

        if abs(sx) <= 1e-8 || abs(sy) <= 1e-8 || abs(sz) <= 1e-8 {
            return VRMTransform(translation: t, rotation: .identity, scale: SIMD3<Float>(sx, sy, sz))
        }
        col0 /= sx
        col1 /= sy
        col2 /= sz

        let q = quaternionFromRotationColumns(col0, col1, col2)
        return VRMTransform(translation: t, rotation: q, scale: SIMD3<Float>(sx, sy, sz))
    }

    private func quaternionFromRotationColumns(
        _ m0: SIMD3<Float>,
        _ m1: SIMD3<Float>,
        _ m2: SIMD3<Float>
    ) -> VRMQuaternion {
        let m00 = m0.x, m01 = m1.x, m02 = m2.x
        let m10 = m0.y, m11 = m1.y, m12 = m2.y
        let m20 = m0.z, m21 = m1.z, m22 = m2.z
        let trace = m00 + m11 + m22

        if trace > 0 {
            let s = sqrt(max(trace + 1.0, 0.0)) * 2.0
            guard s > 1e-8 else { return .identity }
            return VRMQuaternion(
                x: (m21 - m12) / s,
                y: (m02 - m20) / s,
                z: (m10 - m01) / s,
                w: 0.25 * s
            ).normalized
        } else if m00 > m11 && m00 > m22 {
            let s = sqrt(max(1.0 + m00 - m11 - m22, 0.0)) * 2.0
            guard s > 1e-8 else { return .identity }
            return VRMQuaternion(
                x: 0.25 * s,
                y: (m01 + m10) / s,
                z: (m02 + m20) / s,
                w: (m21 - m12) / s
            ).normalized
        } else if m11 > m22 {
            let s = sqrt(max(1.0 + m11 - m00 - m22, 0.0)) * 2.0
            guard s > 1e-8 else { return .identity }
            return VRMQuaternion(
                x: (m01 + m10) / s,
                y: 0.25 * s,
                z: (m12 + m21) / s,
                w: (m02 - m20) / s
            ).normalized
        } else {
            let s = sqrt(max(1.0 + m22 - m00 - m11, 0.0)) * 2.0
            guard s > 1e-8 else { return .identity }
            return VRMQuaternion(
                x: (m02 + m20) / s,
                y: (m12 + m21) / s,
                z: 0.25 * s,
                w: (m10 - m01) / s
            ).normalized
        }
    }
}

// MARK: - VRM 0.x <-> VRM 1.0 Coordinate Conversion

/// Converts geometry, transforms, and physics data from VRM 0.x (`-Z` forward, right-handed Y-up)
/// into VRM 1.0 / glTF 2.0 / RealityKit canonical space (`+Z` forward, right-handed Y-up)
/// by applying a 180-degree rotation around the Y axis (`diag(-1, 1, -1, 1)`).
public enum VRMCoordinateConverter {
    public static let rotY180Matrix = VRMMatrix4x4(
        c0: SIMD4<Float>(-1, 0, 0, 0),
        c1: SIMD4<Float>(0, 1, 0, 0),
        c2: SIMD4<Float>(0, 0, -1, 0),
        c3: SIMD4<Float>(0, 0, 0, 1)
    )

    @inlinable
    public static func convertVRM0PositionToVRM1(_ p: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(-p.x, p.y, -p.z)
    }

    @inlinable
    public static func convertVRM0VectorToVRM1(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(-v.x, v.y, -v.z)
    }

    /// Converts Unity left-handed `+Z` forward `Vector3` fields stored in VRM 0.x JSON extensions
    /// (`firstPersonBoneOffset`, SpringBone `collider.offset`, `gravityDir`) into VRM 1.0 right-handed
    /// `+Z` forward space by negating X only (`(-x, y, +z)`), matching UniVRM `MigrationVector3`.
    @inlinable
    public static func convertVRM0JSONVector3ToVRM1(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(-v.x, v.y, v.z)
    }

    @inlinable
    public static func convertVRM0TangentToVRM1(_ t: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4<Float>(-t.x, t.y, -t.z, t.w)
    }

    @inlinable
    public static func convertVRM0RotationToVRM1(_ q: VRMQuaternion) -> VRMQuaternion {
        VRMQuaternion(x: -q.x, y: q.y, z: -q.z, w: q.w)
    }

    @inlinable
    public static func convertVRM0TransformToVRM1(_ transform: VRMTransform) -> VRMTransform {
        VRMTransform(
            translation: convertVRM0PositionToVRM1(transform.translation),
            rotation: convertVRM0RotationToVRM1(transform.rotation),
            scale: transform.scale
        )
    }

    @inlinable
    public static func convertVRM0MatrixToVRM1(_ m: VRMMatrix4x4) -> VRMMatrix4x4 {
        rotY180Matrix * m * rotY180Matrix
    }
}

// MARK: - Color Space Conversion (IEC 61966-2-1)

/// Shared sRGB <-> Linear RGB transfer functions used across VRM 0.x material migration,
/// RealityKit material/texture generation, and directional light conversion.
public enum VRMColorSpace {
    /// IEC 61966-2-1 sRGB -> Linear RGB transfer function.
    @inlinable
    public static func sRGBToLinear(_ c: Float) -> Float {
        let clamped = max(c, 0.0)
        if clamped <= 0.04045 {
            return clamped / 12.92
        }
        return pow((clamped + 0.055) / 1.055, 2.4)
    }

    @inlinable
    public static func sRGBToLinear(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(sRGBToLinear(v.x), sRGBToLinear(v.y), sRGBToLinear(v.z))
    }

    @inlinable
    public static func sRGBToLinear(_ v: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4<Float>(sRGBToLinear(v.x), sRGBToLinear(v.y), sRGBToLinear(v.z), v.w)
    }

    /// IEC 61966-2-1 Linear RGB -> sRGB transfer function.
    @inlinable
    public static func linearToSRGB(_ linear: Float) -> Float {
        let c = max(linear, 0.0)
        if c <= 0.0031308 {
            return c * 12.92
        }
        return 1.055 * pow(c, 1.0 / 2.4) - 0.055
    }

    @inlinable
    public static func linearToSRGB(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(linearToSRGB(v.x), linearToSRGB(v.y), linearToSRGB(v.z))
    }

    @inlinable
    public static func linearToSRGB(_ v: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4<Float>(linearToSRGB(v.x), linearToSRGB(v.y), linearToSRGB(v.z), v.w)
    }
}

// MARK: - Apple simd Bridging

#if canImport(simd)
public extension VRMQuaternion {
    @inlinable
    var simdQuat: simd_quatf {
        simd_quatf(ix: x, iy: y, iz: z, r: w)
    }

    @inlinable
    init(_ q: simd_quatf) {
        self.init(x: q.imag.x, y: q.imag.y, z: q.imag.z, w: q.real)
    }
}

public extension VRMMatrix4x4 {
    @inlinable
    var simdMatrix: simd_float4x4 {
        simd_float4x4(columns: (c0, c1, c2, c3))
    }

    @inlinable
    init(_ m: simd_float4x4) {
        self.init(c0: m.columns.0, c1: m.columns.1, c2: m.columns.2, c3: m.columns.3)
    }
}
#endif
