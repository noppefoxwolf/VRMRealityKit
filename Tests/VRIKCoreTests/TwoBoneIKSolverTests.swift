import Foundation
import Testing
import VRIKCore

@Suite("TwoBoneIKSolver Tests")
struct TwoBoneIKSolverTests {
    @Test func reachesTargetFromCollinearTPoseArm() {
        // Straight T-pose left arm along +X (VRM 1.0: +X is avatar's left): upper arm 0.3m, lower arm 0.28m
        let a = SIMD3<Float>(0.2, 1.4, 0.0)
        let b = SIMD3<Float>(0.5, 1.4, 0.0)
        let c = SIMD3<Float>(0.78, 1.4, 0.0)
        let target = SIMD3<Float>(0.35, 1.35, 0.35)
        let pole = SIMD3<Float>(0.5, 1.2, -0.4)

        let result = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: target,
            polePosition: pole,
            restBendDirection: SIMD3<Float>(0, 0, -1)
        )

        // Bone lengths are preserved
        #expect(abs(vrikLength(result.solvedMidPosition - a) - 0.3) < 1e-4)
        #expect(abs(vrikLength(result.solvedEndPosition - result.solvedMidPosition) - 0.28) < 1e-4)

        // End effector reaches target accurately
        #expect(vrikLength(result.solvedEndPosition - target) < 1e-3)

        // Mid joint bends toward the pole side (negative Z)
        #expect(result.solvedMidPosition.z < target.z)

        // Upper-bone twist aligns the rest bend normal into the pole plane
        let solvedBendNormal = result.rootDeltaRotation.act(SIMD3<Float>(0, 0, -1))
        let toMidDir = vrikNormalize(result.solvedMidPosition - a)
        let poleDirInPlane = vrikNormalize(vrikProjectOnPlane(pole - a, normal: toMidDir))
        let bendInPlane = vrikNormalize(vrikProjectOnPlane(solvedBendNormal, normal: toMidDir))
        #expect(vrikDot(bendInPlane, poleDirInPlane) > 0.99)
    }

    @Test func respectsOppositePoleDirections() {
        let a = SIMD3<Float>(0, 0, 0)
        let b = SIMD3<Float>(0.3, 0, 0)
        let c = SIMD3<Float>(0.6, 0, 0)
        let target = SIMD3<Float>(0.4, 0, 0)

        let upPole = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: target,
            polePosition: SIMD3<Float>(0.2, 1.0, 0),
            restBendDirection: SIMD3<Float>(0, 0, -1)
        )
        let downPole = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: target,
            polePosition: SIMD3<Float>(0.2, -1.0, 0),
            restBendDirection: SIMD3<Float>(0, 0, -1)
        )

        #expect(upPole.solvedMidPosition.y > 0.15)
        #expect(downPole.solvedMidPosition.y < -0.15)
        #expect(vrikLength(upPole.solvedEndPosition - target) < 1e-3)
        #expect(vrikLength(downPole.solvedEndPosition - target) < 1e-3)
    }

    @Test func softReachMarginSmoothlyDampsNearFullExtension() {
        let a = SIMD3<Float>(0, 1, 0)
        let b = SIMD3<Float>(0.3, 1, 0)
        let c = SIMD3<Float>(0.6, 1, 0)
        let target = SIMD3<Float>(0.599, 1, 0)

        let hard = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: target,
            polePosition: SIMD3<Float>(0.3, 1, -0.5),
            softReachMargin: 0.0
        )
        let soft = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: target,
            polePosition: SIMD3<Float>(0.3, 1, -0.5),
            softReachMargin: 0.04
        )

        let hardDist = vrikLength(hard.solvedEndPosition - a)
        let softDist = vrikLength(soft.solvedEndPosition - a)
        #expect(softDist < hardDist)
        #expect(softDist > 0.57)
    }

    @Test func handlesOverextensionCollapseAndZeroWeightWithoutNaN() {
        let a = SIMD3<Float>(0, 1, 0)
        let b = SIMD3<Float>(0.3, 1, 0)
        let c = SIMD3<Float>(0.6, 1, 0)

        // Far beyond maximum reach (0.6m)
        let far = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: SIMD3<Float>(5.0, 1.0, 0.0),
            polePosition: SIMD3<Float>(0.3, 0.5, -0.5),
            softReachMargin: 0.02
        )
        #expect(far.solvedEndPosition.x.isFinite && far.solvedEndPosition.y.isFinite && far.solvedEndPosition.z.isFinite)
        #expect(abs(vrikLength(far.solvedEndPosition - a) - 0.6) < 0.02)

        // Collapsed near root
        let near = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: a + SIMD3<Float>(0.0001, 0, 0),
            polePosition: SIMD3<Float>(0.3, 0.5, -0.5)
        )
        #expect(near.solvedEndPosition.x.isFinite && near.solvedMidPosition.y.isFinite)

        // Zero weight returns identity
        let zeroWeight = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: SIMD3<Float>(0.2, 1.3, 0.3),
            weight: 0
        )
        #expect(zeroWeight.rootDeltaRotation == .identity)
        #expect(zeroWeight.midDeltaRotation == .identity)
    }
}
