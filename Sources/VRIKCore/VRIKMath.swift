import Foundation
#if canImport(simd)
import simd
#endif

// MARK: - Vector Helpers

@inlinable
public func vrikDot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z
}

@inlinable
public func vrikCross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3<Float>(
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    )
}

@inlinable
public func vrikLengthSquared(_ v: SIMD3<Float>) -> Float {
    vrikDot(v, v)
}

@inlinable
public func vrikLength(_ v: SIMD3<Float>) -> Float {
    sqrt(vrikLengthSquared(v))
}

@inlinable
public func vrikNormalize(_ v: SIMD3<Float>, fallback: SIMD3<Float> = SIMD3<Float>(0, 1, 0)) -> SIMD3<Float> {
    let lenSq = vrikLengthSquared(v)
    guard lenSq > 1e-12 else { return fallback }
    return v / sqrt(lenSq)
}

@inlinable
public func vrikProjectOnPlane(_ v: SIMD3<Float>, normal: SIMD3<Float>) -> SIMD3<Float> {
    let n = vrikNormalize(normal)
    return v - vrikDot(v, n) * n
}

@inlinable
public func vrikLerp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, t: Float) -> SIMD3<Float> {
    a + (b - a) * t
}

@inlinable
public func vrikClamp(_ value: Float, min minValue: Float, max maxValue: Float) -> Float {
    Swift.min(Swift.max(value, minValue), maxValue)
}

// MARK: - VRIKQuaternion

/// Cross-platform unit quaternion (`x, y, z, w`) so `VRIKCore` can be built and tested
/// identically on Linux and Apple platforms without depending on `simd` or `RealityKit`.
public struct VRIKQuaternion: Sendable, Equatable, Hashable {
    public var x: Float
    public var y: Float
    public var z: Float
    public var w: Float

    public static let identity = VRIKQuaternion(x: 0, y: 0, z: 0, w: 1)

    @inlinable
    public init(x: Float, y: Float, z: Float, w: Float) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    @inlinable
    public init(angle: Float, axis: SIMD3<Float>) {
        let n = vrikNormalize(axis)
        let half = angle * 0.5
        let s = sin(half)
        self.x = n.x * s
        self.y = n.y * s
        self.z = n.z * s
        self.w = cos(half)
    }

    /// Shortest-arc quaternion rotating vector `from` to `to`.
    public init(from: SIMD3<Float>, to: SIMD3<Float>) {
        let fLenSq = vrikLengthSquared(from)
        let tLenSq = vrikLengthSquared(to)
        guard fLenSq > 1e-12, tLenSq > 1e-12 else {
            self = .identity
            return
        }
        let f = from / sqrt(fLenSq)
        let t = to / sqrt(tLenSq)
        let d = vrikDot(f, t)
        if d >= 1.0 - 1e-6 {
            self = .identity
            return
        }
        if d <= -1.0 + 1e-6 {
            var ortho = vrikCross(SIMD3<Float>(1, 0, 0), f)
            if vrikLengthSquared(ortho) < 1e-6 {
                ortho = vrikCross(SIMD3<Float>(0, 1, 0), f)
            }
            self.init(angle: .pi, axis: vrikNormalize(ortho))
            return
        }
        let c = vrikCross(f, t)
        let s = sqrt((1.0 + d) * 2.0)
        let invS = 1.0 / s
        self = VRIKQuaternion(x: c.x * invS, y: c.y * invS, z: c.z * invS, w: s * 0.5).normalized
    }

    /// Intrinsic YXZ Euler angles (yaw around Y, pitch around X, roll around Z) in radians.
    public init(eulerYXZ yaw: Float, pitch: Float, roll: Float = 0) {
        let qy = VRIKQuaternion(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qx = VRIKQuaternion(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
        let qz = VRIKQuaternion(angle: roll, axis: SIMD3<Float>(0, 0, 1))
        self = (qy * qx * qz).normalized
    }

    @inlinable
    public var lengthSquared: Float {
        x * x + y * y + z * z + w * w
    }

    @inlinable
    public var normalized: VRIKQuaternion {
        let lenSq = lengthSquared
        guard lenSq > 1e-12 else { return .identity }
        let inv = 1.0 / sqrt(lenSq)
        return VRIKQuaternion(x: x * inv, y: y * inv, z: z * inv, w: w * inv)
    }

    @inlinable
    public var conjugate: VRIKQuaternion {
        VRIKQuaternion(x: -x, y: -y, z: -z, w: w)
    }

    @inlinable
    public var inverse: VRIKQuaternion {
        let lenSq = lengthSquared
        guard lenSq > 1e-12 else { return .identity }
        let inv = 1.0 / lenSq
        return VRIKQuaternion(x: -x * inv, y: -y * inv, z: -z * inv, w: w * inv)
    }

    /// Shortest rotation angle in radians (`0 ... pi`).
    public var angle: Float {
        let q = normalized
        return 2.0 * acos(vrikClamp(abs(q.w), min: 0, max: 1))
    }

    /// Returns a copy of this rotation clamped so its angle does not exceed `maxRadians`.
    public func clamped(maxAngle maxRadians: Float) -> VRIKQuaternion {
        let currentAngle = angle
        guard currentAngle > maxRadians, currentAngle > 1e-6 else { return normalized }
        return VRIKQuaternion.slerp(.identity, self, t: maxRadians / currentAngle)
    }

    /// Decomposes this rotation into `swing * twist` where `twist` rotates purely around `axis`.
    public func swingTwist(around axis: SIMD3<Float>) -> (swing: VRIKQuaternion, twist: VRIKQuaternion) {
        let q = normalized
        let n = vrikNormalize(axis)
        let imag = SIMD3<Float>(q.x, q.y, q.z)
        let proj = n * vrikDot(imag, n)
        let rawTwist = VRIKQuaternion(x: proj.x, y: proj.y, z: proj.z, w: q.w)
        let twist: VRIKQuaternion = rawTwist.lengthSquared > 1e-10 ? rawTwist.normalized : .identity
        let swing = (q * twist.inverse).normalized
        return (swing, twist)
    }

    /// Rotates a 3D vector by this unit quaternion.
    @inlinable
    public func act(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let qv = SIMD3<Float>(x, y, z)
        let t = 2.0 * vrikCross(qv, v)
        return v + w * t + vrikCross(qv, t)
    }

    /// Extracts the yaw angle around the +Y axis (right-handed, +Z forward) in radians.
    public var yaw: Float {
        let forward = act(SIMD3<Float>(0, 0, 1))
        let planar = SIMD3<Float>(forward.x, 0, forward.z)
        guard vrikLengthSquared(planar) > 1e-8 else { return 0 }
        return atan2(planar.x, planar.z)
    }

    /// Spherical linear interpolation between `a` and `b` along the shortest arc.
    public static func slerp(_ a: VRIKQuaternion, _ b: VRIKQuaternion, t: Float) -> VRIKQuaternion {
        let clampedT = vrikClamp(t, min: 0, max: 1)
        let qa = a.normalized
        var qb = b.normalized
        var dot = qa.x * qb.x + qa.y * qb.y + qa.z * qb.z + qa.w * qb.w
        if dot < 0 {
            qb = VRIKQuaternion(x: -qb.x, y: -qb.y, z: -qb.z, w: -qb.w)
            dot = -dot
        }
        if dot > 0.9995 {
            return VRIKQuaternion(
                x: qa.x + (qb.x - qa.x) * clampedT,
                y: qa.y + (qb.y - qa.y) * clampedT,
                z: qa.z + (qb.z - qa.z) * clampedT,
                w: qa.w + (qb.w - qa.w) * clampedT
            ).normalized
        }
        let theta0 = acos(vrikClamp(dot, min: -1, max: 1))
        let theta = theta0 * clampedT
        let sinTheta = sin(theta)
        let sinTheta0 = sin(theta0)
        let s0 = cos(theta) - dot * sinTheta / sinTheta0
        let s1 = sinTheta / sinTheta0
        return VRIKQuaternion(
            x: s0 * qa.x + s1 * qb.x,
            y: s0 * qa.y + s1 * qb.y,
            z: s0 * qa.z + s1 * qb.z,
            w: s0 * qa.w + s1 * qb.w
        ).normalized
    }

    @inlinable
    public static func * (lhs: VRIKQuaternion, rhs: VRIKQuaternion) -> VRIKQuaternion {
        VRIKQuaternion(
            x: lhs.w * rhs.x + lhs.x * rhs.w + lhs.y * rhs.z - lhs.z * rhs.y,
            y: lhs.w * rhs.y - lhs.x * rhs.z + lhs.y * rhs.w + lhs.z * rhs.x,
            z: lhs.w * rhs.z + lhs.x * rhs.y - lhs.y * rhs.x + lhs.z * rhs.w,
            w: lhs.w * rhs.w - lhs.x * rhs.x - lhs.y * rhs.y - lhs.z * rhs.z
        )
    }

    #if canImport(simd)
    @inlinable
    public init(_ q: simd_quatf) {
        self.init(x: q.imag.x, y: q.imag.y, z: q.imag.z, w: q.real)
    }

    @inlinable
    public var simdQuat: simd_quatf {
        simd_quatf(ix: x, iy: y, iz: z, r: w)
    }
    #endif
}

// MARK: - VRIKTransform

/// Cross-platform TRS transform used by `VRIKSkeletonPose`.
public struct VRIKTransform: Sendable, Equatable {
    public var translation: SIMD3<Float>
    public var rotation: VRIKQuaternion
    public var scale: SIMD3<Float>

    public static let identity = VRIKTransform()

    public init(
        translation: SIMD3<Float> = .zero,
        rotation: VRIKQuaternion = .identity,
        scale: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
    ) {
        self.translation = translation
        self.rotation = rotation
        self.scale = scale
    }

    /// Composes `parent * child` in TRS form (exact for uniform / non-sheared skeletal hierarchies).
    public func composed(with child: VRIKTransform) -> VRIKTransform {
        let scaledChildTranslation = SIMD3<Float>(
            child.translation.x * scale.x,
            child.translation.y * scale.y,
            child.translation.z * scale.z
        )
        return VRIKTransform(
            translation: translation + rotation.act(scaledChildTranslation),
            rotation: (rotation * child.rotation).normalized,
            scale: SIMD3<Float>(
                scale.x * child.scale.x,
                scale.y * child.scale.y,
                scale.z * child.scale.z
            )
        )
    }
}
