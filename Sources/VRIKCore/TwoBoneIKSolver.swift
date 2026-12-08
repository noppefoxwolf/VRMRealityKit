import Foundation

/// Output of an analytic two-bone IK solve in model space.
public struct TwoBoneIKResult: Sendable, Equatable {
    /// Model-space delta rotation to apply to the root joint (e.g. upper arm / upper leg).
    public let rootDeltaRotation: VRIKQuaternion
    /// Model-space delta rotation to apply to the mid joint (e.g. lower arm / lower leg)
    /// *after* `rootDeltaRotation` has rotated the limb.
    public let midDeltaRotation: VRIKQuaternion
    /// Resulting mid-joint position in model space.
    public let solvedMidPosition: SIMD3<Float>
    /// Resulting end-effector position in model space.
    public let solvedEndPosition: SIMD3<Float>
}

/// Analytic law-of-cosines two-bone IK solver with pole-plane control.
///
/// Formulated directly in the target/pole plane so collinear rest poses (such as T-pose arms
/// and straight legs) solve deterministically without axis-flip singularities.
public enum TwoBoneIKSolver {
    /// Solves a two-bone limb `(root -> mid -> end)` toward `targetPosition` with bend direction guided by `polePosition`.
    ///
    /// - Parameters:
    ///   - rootPosition: Current model-space position of the root joint (e.g. upper arm).
    ///   - midPosition: Current model-space position of the middle joint (e.g. elbow / knee).
    ///   - endPosition: Current model-space position of the end effector (e.g. hand / foot).
    ///   - targetPosition: Desired model-space position of the end effector.
    ///   - polePosition: Optional model-space hint indicating which direction the middle joint should bend toward.
    ///   - weight: Blend factor in `0...1`.
    public static func solve(
        rootPosition a: SIMD3<Float>,
        midPosition b: SIMD3<Float>,
        endPosition c: SIMD3<Float>,
        targetPosition target: SIMD3<Float>,
        polePosition pole: SIMD3<Float>? = nil,
        weight: Float = 1.0
    ) -> TwoBoneIKResult {
        let clampedWeight = vrikClamp(weight, min: 0, max: 1)
        let ab = b - a
        let bc = c - b
        let len1 = vrikLength(ab)
        let len2 = vrikLength(bc)
        let at = target - a
        let rawDist = vrikLength(at)

        guard clampedWeight > 1e-5, len1 > 1e-5, len2 > 1e-5, rawDist > 1e-5 else {
            return TwoBoneIKResult(
                rootDeltaRotation: .identity,
                midDeltaRotation: .identity,
                solvedMidPosition: b,
                solvedEndPosition: c
            )
        }

        let dirAB = ab / len1
        let dirBC = bc / len2
        let u = at / rawDist

        // Clamp distance slightly inside the reachable annulus to avoid full-extension singularities.
        let eps: Float = 1e-4
        let minDist = abs(len1 - len2) + eps
        let maxDist = (len1 + len2) - eps
        let d = vrikClamp(rawDist, min: minDist, max: maxDist)

        // Determine the bend direction v orthogonal to u in the pole plane.
        let v = resolveBendDirection(u: u, root: a, mid: b, pole: pole)

        // Law of cosines for the angle at root A between u and AB*.
        let cosAlpha = vrikClamp((len1 * len1 + d * d - len2 * len2) / (2.0 * len1 * d), min: -1.0, max: 1.0)
        let sinAlpha = sqrt(max(0.0, 1.0 - cosAlpha * cosAlpha))

        let desiredDirAB = vrikNormalize(u * cosAlpha + v * sinAlpha, fallback: dirAB)
        let solvedMid = a + desiredDirAB * len1
        let solvedEnd = a + u * d
        let desiredDirBC = vrikNormalize(solvedEnd - solvedMid, fallback: desiredDirAB)

        // 1. Rotate root so AB aligns with desiredDirAB.
        let fullRootDelta = VRIKQuaternion(from: dirAB, to: desiredDirAB)
        let rootDelta = clampedWeight < 0.9999
            ? VRIKQuaternion.slerp(.identity, fullRootDelta, t: clampedWeight)
            : fullRootDelta

        // 2. After root rotates the chain, rotate mid so BC aligns with desiredDirBC.
        let rotatedDirBC = rootDelta.act(dirBC)
        let fullMidDelta = VRIKQuaternion(from: rotatedDirBC, to: desiredDirBC)
        let midDelta = clampedWeight < 0.9999
            ? VRIKQuaternion.slerp(.identity, fullMidDelta, t: clampedWeight)
            : fullMidDelta

        let actualMid = a + rootDelta.act(ab)
        let actualEnd = actualMid + (midDelta * rootDelta).act(bc)

        return TwoBoneIKResult(
            rootDeltaRotation: rootDelta.normalized,
            midDeltaRotation: midDelta.normalized,
            solvedMidPosition: actualMid,
            solvedEndPosition: actualEnd
        )
    }

    private static func resolveBendDirection(
        u: SIMD3<Float>,
        root a: SIMD3<Float>,
        mid b: SIMD3<Float>,
        pole: SIMD3<Float>?
    ) -> SIMD3<Float> {
        if let pole {
            let projectedPole = vrikProjectOnPlane(pole - a, normal: u)
            if vrikLengthSquared(projectedPole) > 1e-8 {
                return vrikNormalize(projectedPole)
            }
        }
        let projectedMid = vrikProjectOnPlane(b - a, normal: u)
        if vrikLengthSquared(projectedMid) > 1e-8 {
            return vrikNormalize(projectedMid)
        }
        let ref: SIMD3<Float> = abs(u.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        return vrikNormalize(vrikCross(ref, u))
    }
}
