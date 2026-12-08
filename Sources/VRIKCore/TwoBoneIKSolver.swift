import Foundation

/// Output of an analytic two-bone IK solve in model space.
public struct TwoBoneIKResult: Sendable, Equatable {
    /// Model-space delta rotation to apply to the root joint (e.g. upper arm / upper leg),
    /// including pole-plane twist alignment so the mid joint bends cleanly without mesh torsion.
    public let rootDeltaRotation: VRIKQuaternion
    /// Model-space delta rotation to apply to the mid joint (e.g. lower arm / lower leg)
    /// *after* `rootDeltaRotation` has rotated the limb.
    public let midDeltaRotation: VRIKQuaternion
    /// Resulting mid-joint position in model space.
    public let solvedMidPosition: SIMD3<Float>
    /// Resulting end-effector position in model space.
    public let solvedEndPosition: SIMD3<Float>
}

/// Analytic law-of-cosines two-bone IK solver with pole-plane twist alignment and soft reach damping.
///
/// Formulated directly in the target/pole plane so collinear rest poses (such as T-pose arms
/// and straight legs) solve deterministically without axis-flip singularities, while aligning
/// the upper segment's roll to the pole plane so elbows and knees flex along a clean hinge axis.
public enum TwoBoneIKSolver {
    /// Solves a two-bone limb `(root -> mid -> end)` toward `targetPosition` with bend direction guided by `polePosition`.
    ///
    /// - Parameters:
    ///   - rootPosition: Current model-space position of the root joint (e.g. upper arm).
    ///   - midPosition: Current model-space position of the middle joint (e.g. elbow / knee).
    ///   - endPosition: Current model-space position of the end effector (e.g. hand / foot).
    ///   - targetPosition: Desired model-space position of the end effector.
    ///   - polePosition: Optional model-space hint indicating which direction the middle joint should bend toward.
    ///   - restBendDirection: Optional model-space unit vector indicating the limb's anatomical bend direction
    ///     in its current/rest pose (e.g. `-Z` for elbows, `+Z` for knees). Used to align the upper bone's twist
    ///     into the pole plane so the limb never twists unnaturally.
    ///   - softReachMargin: Fractional margin (`0...0.08`) near full extension where reach smoothly damps
    ///     to prevent sudden knee/elbow snapping.
    ///   - weight: Blend factor in `0...1`.
    public static func solve(
        rootPosition a: SIMD3<Float>,
        midPosition b: SIMD3<Float>,
        endPosition c: SIMD3<Float>,
        targetPosition target: SIMD3<Float>,
        polePosition pole: SIMD3<Float>? = nil,
        restBendDirection: SIMD3<Float>? = nil,
        softReachMargin: Float = 0.0,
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

        // Clamp distance inside reachable annulus with optional smooth asymptotic damping near full extension.
        let eps: Float = 1e-4
        let minDist = abs(len1 - len2) + eps
        let totalLen = len1 + len2
        let maxDist = totalLen - eps
        let d: Float
        let margin = vrikClamp(softReachMargin, min: 0, max: 0.08)
        if margin > 1e-5 {
            let softStart = totalLen * (1.0 - margin)
            if rawDist > softStart {
                let excess = rawDist - softStart
                let span = max(maxDist - softStart, eps)
                // Smooth asymptotic approach: softStart + span * (1 - exp(-excess / span))
                let damped = softStart + span * (1.0 - exp(-excess / span))
                d = vrikClamp(damped, min: minDist, max: maxDist)
            } else {
                d = vrikClamp(rawDist, min: minDist, max: maxDist)
            }
        } else {
            d = vrikClamp(rawDist, min: minDist, max: maxDist)
        }

        // Determine the bend direction v orthogonal to u in the pole plane.
        let v = resolveBendDirection(u: u, root: a, mid: b, pole: pole, restBendDirection: restBendDirection)

        // Law of cosines for the angle at root A between u and AB*.
        let cosAlpha = vrikClamp((len1 * len1 + d * d - len2 * len2) / (2.0 * len1 * d), min: -1.0, max: 1.0)
        let sinAlpha = sqrt(max(0.0, 1.0 - cosAlpha * cosAlpha))

        let desiredDirAB = vrikNormalize(u * cosAlpha + v * sinAlpha, fallback: dirAB)
        let solvedMid = a + desiredDirAB * len1
        let solvedEnd = a + u * d
        let desiredDirBC = vrikNormalize(solvedEnd - solvedMid, fallback: desiredDirAB)

        // 1. Swing root so AB aligns with desiredDirAB.
        let swingRoot = VRIKQuaternion(from: dirAB, to: desiredDirAB)

        // 2. Twist root around desiredDirAB so the upper bone's anatomical bend plane aligns with the pole plane.
        //    This keeps the elbow/knee hinge aligned with the mesh topology and eliminates upper-limb torsion.
        let fullRootDelta: VRIKQuaternion
        if let restBend = restBendDirection {
            let currentBendPlane = vrikProjectOnPlane(swingRoot.act(restBend), normal: desiredDirAB)
            let desiredBendPlane = vrikProjectOnPlane(v, normal: desiredDirAB)
            if vrikLengthSquared(currentBendPlane) > 1e-8 && vrikLengthSquared(desiredBendPlane) > 1e-8 {
                let twistRoot = VRIKQuaternion(
                    from: vrikNormalize(currentBendPlane),
                    to: vrikNormalize(desiredBendPlane)
                )
                fullRootDelta = (twistRoot * swingRoot).normalized
            } else {
                fullRootDelta = swingRoot
            }
        } else {
            fullRootDelta = swingRoot
        }

        let rootDelta = clampedWeight < 0.9999
            ? VRIKQuaternion.slerp(.identity, fullRootDelta, t: clampedWeight)
            : fullRootDelta

        // 3. After root rotates the chain, rotate mid so BC aligns with desiredDirBC.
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
        pole: SIMD3<Float>?,
        restBendDirection: SIMD3<Float>?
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
        if let restBendDirection {
            let projectedRest = vrikProjectOnPlane(restBendDirection, normal: u)
            if vrikLengthSquared(projectedRest) > 1e-8 {
                return vrikNormalize(projectedRest)
            }
        }
        let ref: SIMD3<Float> = abs(u.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        return vrikNormalize(vrikCross(ref, u))
    }
}
