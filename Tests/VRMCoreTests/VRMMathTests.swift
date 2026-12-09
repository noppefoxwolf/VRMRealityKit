import Foundation
import Testing
@testable import VRMCore

@Suite("VRMMath & CoordinateConverter Tests")
struct VRMMathTests {
    private func approxEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, eps: Float = 1e-4) -> Bool {
        abs(a.x - b.x) < eps && abs(a.y - b.y) < eps && abs(a.z - b.z) < eps
    }

    @Test func quaternionRotatesVectorsAccurately() {
        let q = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        let rotated = q.act(SIMD3<Float>(0, 0, 1))
        // Right-handed +90 deg around +Y maps +Z to +X
        #expect(approxEqual(rotated, SIMD3<Float>(1, 0, 0)))
    }

    @Test func quaternionFromToHandlesNormalAndAntiparallelVectors() {
        let q90 = VRMQuaternion(from: SIMD3<Float>(0, 0, 1), to: SIMD3<Float>(1, 0, 0))
        #expect(approxEqual(q90.act(SIMD3<Float>(0, 0, 1)), SIMD3<Float>(1, 0, 0)))

        let q180 = VRMQuaternion(from: SIMD3<Float>(0, 1, 0), to: SIMD3<Float>(0, -1, 0))
        #expect(approxEqual(q180.act(SIMD3<Float>(0, 1, 0)), SIMD3<Float>(0, -1, 0)))
    }

    @Test func quaternionSlerpInterpolatesMidpoint() {
        let a = VRMQuaternion.identity
        let b = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        let mid = VRMQuaternion.slerp(a, b, t: 0.5)
        let rotated = mid.act(SIMD3<Float>(0, 0, 1))
        let expected = SIMD3<Float>(sin(.pi / 4), 0, cos(.pi / 4))
        #expect(approxEqual(rotated, expected))
    }

    @Test func matrixTRSComposeAndDecomposeRoundTrip() {
        let t = SIMD3<Float>(1.5, -2.0, 3.25)
        let r = VRMQuaternion(angle: 0.7, axis: SIMD3<Float>(0, 1, 0)).normalized
        let s = SIMD3<Float>(2.0, 1.5, 0.5)
        let original = VRMTransform(translation: t, rotation: r, scale: s)

        let matrix = VRMMatrix4x4(transform: original)
        let decomposed = matrix.decomposedTransform()

        #expect(approxEqual(decomposed.translation, t))
        #expect(approxEqual(decomposed.scale, s))
        #expect(approxEqual(decomposed.rotation.act(SIMD3<Float>(0, 0, 1)), r.act(SIMD3<Float>(0, 0, 1))))
    }

    @Test func vrm0ToVrm1CoordinateConversionRotates180AroundY() {
        // VRM 0.x forward (-Z) becomes VRM 1.0 forward (+Z)
        let pos0 = SIMD3<Float>(1.0, 2.0, -3.0)
        let pos1 = VRMCoordinateConverter.convertVRM0PositionToVRM1(pos0)
        #expect(approxEqual(pos1, SIMD3<Float>(-1.0, 2.0, 3.0)))

        // Rotation conversion: R_y(180) * q * R_y(180)^-1 preserves Y rotation, negates X and Z
        let q0 = VRMQuaternion(angle: 0.5, axis: SIMD3<Float>(1, 0, 0))
        let q1 = VRMCoordinateConverter.convertVRM0RotationToVRM1(q0)
        let v0 = q0.act(SIMD3<Float>(0, 1, 0))
        let v1FromConverted = q1.act(VRMCoordinateConverter.convertVRM0VectorToVRM1(SIMD3<Float>(0, 1, 0)))
        let v1Expected = VRMCoordinateConverter.convertVRM0VectorToVRM1(v0)
        #expect(approxEqual(v1FromConverted, v1Expected))

        // Matrix conjugation preserves transformed points
        let m0 = VRMMatrix4x4(transform: VRMTransform(
            translation: SIMD3<Float>(1, 2, 3),
            rotation: VRMQuaternion(angle: 0.4, axis: SIMD3<Float>(0, 0, 1)),
            scale: SIMD3<Float>(1, 1, 1)
        ))
        let m1 = VRMCoordinateConverter.convertVRM0MatrixToVRM1(m0)
        let p0 = SIMD3<Float>(0.5, 1.0, -0.5)
        let transformed0ThenConverted = VRMCoordinateConverter.convertVRM0PositionToVRM1(m0.transformPoint(p0))
        let convertedThenTransformed1 = m1.transformPoint(VRMCoordinateConverter.convertVRM0PositionToVRM1(p0))
        #expect(approxEqual(transformed0ThenConverted, convertedThenTransformed1))
    }

    @Test func colorSpaceConversionsRoundTripAndClampNegatives() {
        #expect(VRMColorSpace.sRGBToLinear(-0.2) == 0.0)
        #expect(VRMColorSpace.linearToSRGB(-0.2) == 0.0)
        #expect(abs(VRMColorSpace.sRGBToLinear(0.04045) - (0.04045 / 12.92)) < 1e-6)
        #expect(abs(VRMColorSpace.linearToSRGB(0.0031308) - (0.0031308 * 12.92)) < 1e-6)

        for sample: Float in [0.0, 0.02, 0.25, 0.5, 0.8, 1.0] {
            let linear = VRMColorSpace.sRGBToLinear(sample)
            let roundTrip = VRMColorSpace.linearToSRGB(linear)
            #expect(abs(roundTrip - sample) < 1e-5)
            #expect(abs(VRMLoaderCore.sRGBToLinear(sample) - linear) < 1e-6)
        }

        let srgb4 = SIMD4<Float>(0.5, 0.25, 0.75, 0.42)
        let lin4 = VRMColorSpace.sRGBToLinear(srgb4)
        #expect(abs(lin4.w - 0.42) < 1e-6)
        let back4 = VRMColorSpace.linearToSRGB(lin4)
        #expect(abs(back4.x - srgb4.x) < 1e-5)
        #expect(abs(back4.y - srgb4.y) < 1e-5)
        #expect(abs(back4.z - srgb4.z) < 1e-5)
        #expect(abs(back4.w - 0.42) < 1e-6)
    }
}
