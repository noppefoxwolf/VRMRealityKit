#if canImport(RealityKit) && canImport(Metal)
import Foundation
import Metal
import RealityKit
import simd
import Testing
import VRMCore
@testable import VRMRealityKit

@Suite("MToon Shader & Control Texture Optimization")
struct MToonShaderOptimizationTests {

    @Test("7x1 RGB control texture encoding roundtrips all 19 parameters accurately")
    @MainActor
    func controlTextureEncodingRoundtrip() {
        let dir = simd_normalize(SIMD3<Float>(0.45, 0.75, -0.50))
        let color = SIMD3<Float>(1.2, 0.8, 0.4)
        let uvScale = SIMD2<Float>(1.5, 0.75)
        let uvOffset = SIMD2<Float>(-0.25, 0.5)
        let baseAlpha: Float = 0.65
        let isOpaque = false
        let normalScale: Float = 1.75
        let emissiveStrength: Float = 4.0
        let rimLightingMix: Float = 0.35

        let bytes = VRMMaterialHelpers.encodeMToonControlBytes(
            direction: dir,
            color: color,
            uvScale: uvScale,
            uvOffset: uvOffset,
            baseAlpha: baseAlpha,
            isOpaque: isOpaque,
            normalScale: normalScale,
            emissiveStrength: emissiveStrength,
            rimLightingMix: rimLightingMix
        )

        #expect(bytes.count == VRMMaterialHelpers.mtoonControlTextureWidth * 4)
        // Verify alpha channel is always 255 (noneSkipLast / no premultiplied alpha corruption)
        for px in 0..<VRMMaterialHelpers.mtoonControlTextureWidth {
            #expect(bytes[px * 4 + 3] == 255)
        }

        func f(_ px: Int, _ ch: Int) -> Float { Float(bytes[px * 4 + ch]) / 255.0 }
        func u8(_ px: Int, _ ch: Int) -> Float { Float(bytes[px * 4 + ch]) }

        let decDir = simd_normalize(SIMD3<Float>(f(0, 0), f(0, 1), f(0, 2)) * 2.0 - 1.0)
        let decColor = SIMD3<Float>(f(1, 0), f(1, 1), f(1, 2)) * 2.0
        let decUvScale = SIMD2<Float>(
            ((u8(2, 0) * 256.0 + u8(2, 1)) / 65536.0) * 4.0,
            ((u8(2, 2) * 256.0 + u8(3, 0)) / 65536.0) * 4.0
        )
        let decUvOffset = SIMD2<Float>(
            (((u8(3, 1) * 256.0 + u8(3, 2)) / 65536.0) - 0.5) * 4.0,
            (((u8(4, 0) * 256.0 + u8(4, 1)) / 65536.0) - 0.5) * 4.0
        )
        let decBaseAlpha = f(4, 2)
        let decIsOpaque = f(5, 0) > 0.5
        let decNormalScale = f(5, 1) * 4.0
        let decEmissiveStr = f(5, 2) * 16.0
        let decRimLightMix = f(6, 0)

        #expect(simd_length(decDir - dir) < 0.02)
        #expect(simd_length(decColor - color) < 0.02)
        #expect(abs(decUvScale.x - uvScale.x) < 1e-4)
        #expect(abs(decUvScale.y - uvScale.y) < 1e-4)
        #expect(abs(decUvOffset.x - uvOffset.x) < 1e-4)
        #expect(abs(decUvOffset.y - uvOffset.y) < 1e-4)
        #expect(abs(decBaseAlpha - baseAlpha) < 0.01)
        #expect(decIsOpaque == isOpaque)
        #expect(abs(decNormalScale - normalScale) < 0.02)
        #expect(abs(decEmissiveStr - emissiveStrength) < 0.1)
        #expect(abs(decRimLightMix - rimLightingMix) < 0.01)
    }

    @Test("Control texture creation succeeds and measures optimized CPU time")
    @MainActor
    func controlTextureCreationBenchmark() {
        let clock = ContinuousClock()
        let iterations = 200
        let elapsed = clock.measure {
            for i in 0..<iterations {
                let t = Float(i) / Float(iterations)
                let tex = VRMMaterialHelpers.makeMToonControlTexture(
                    direction: SIMD3<Float>(0.45, 0.75, 0.50),
                    color: SIMD3<Float>(1.0, 0.9, 0.8),
                    uvScale: SIMD2<Float>(1.0 + t * 0.5, 1.0),
                    uvOffset: SIMD2<Float>(t * 0.25, -0.25),
                    baseAlpha: 0.85,
                    isOpaque: false,
                    normalScale: 1.5,
                    emissiveStrength: 2.0,
                    rimLightingMix: 0.75
                )
                #expect(tex != nil)
            }
        }
        print("[BENCH][CPU] makeMToonControlTexture (7x1 RGB) x\(iterations): \(elapsed)")
    }

    @Test("GPU benchmark: old 19-sample R-only vs new 7-read RGB + static UV fast-path")
    @MainActor
    func gpuControlDecodeAndUVAnimBenchmark() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue()
        else {
            Issue.record("No Metal device available")
            return
        }

        let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        inline float2 mtoonAnimateUV_old(float2 uv, float time, float scrollX, float scrollY, float rotSpeed, float mask) {
            float t = time * mask;
            float2 centered = uv - float2(0.5f, 0.5f);
            float angle = -t * rotSpeed;
            float c = cos(angle);
            float s = sin(angle);
            float2 rotated = float2(centered.x * c - centered.y * s, centered.x * s + centered.y * c) + float2(0.5f, 0.5f);
            return rotated + float2(scrollX * t, -scrollY * t);
        }

        kernel void bench_old_19samples(
            texture2d<half, access::sample> ctrlTex [[texture(0)]],
            texture2d<half, access::sample> aoTex   [[texture(1)]],
            texture2d<half, access::write>  outTex  [[texture(2)]],
            constant float4 &animParams             [[buffer(0)]],
            uint2 gid                               [[thread_position_in_grid]]
        ) {
            constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear);
            constexpr sampler nearestClamp(coord::normalized, address::clamp_to_edge, filter::nearest);
            constexpr float ctrlW = 20.0f;

            float ctrlLx      = float(ctrlTex.sample(nearestClamp, float2( 0.5f / ctrlW, 0.5f)).r);
            float ctrlLy      = float(ctrlTex.sample(nearestClamp, float2( 1.5f / ctrlW, 0.5f)).r);
            float ctrlLz      = float(ctrlTex.sample(nearestClamp, float2( 2.5f / ctrlW, 0.5f)).r);
            float ctrlCr      = float(ctrlTex.sample(nearestClamp, float2( 3.5f / ctrlW, 0.5f)).r);
            float ctrlCg      = float(ctrlTex.sample(nearestClamp, float2( 4.5f / ctrlW, 0.5f)).r);
            float ctrlCb      = float(ctrlTex.sample(nearestClamp, float2( 5.5f / ctrlW, 0.5f)).r);
            float sxHi        = round(float(ctrlTex.sample(nearestClamp, float2( 6.5f / ctrlW, 0.5f)).r) * 255.0f);
            float sxLo        = round(float(ctrlTex.sample(nearestClamp, float2( 7.5f / ctrlW, 0.5f)).r) * 255.0f);
            float syHi        = round(float(ctrlTex.sample(nearestClamp, float2( 8.5f / ctrlW, 0.5f)).r) * 255.0f);
            float syLo        = round(float(ctrlTex.sample(nearestClamp, float2( 9.5f / ctrlW, 0.5f)).r) * 255.0f);
            float oxHi        = round(float(ctrlTex.sample(nearestClamp, float2(10.5f / ctrlW, 0.5f)).r) * 255.0f);
            float oxLo        = round(float(ctrlTex.sample(nearestClamp, float2(11.5f / ctrlW, 0.5f)).r) * 255.0f);
            float oyHi        = round(float(ctrlTex.sample(nearestClamp, float2(12.5f / ctrlW, 0.5f)).r) * 255.0f);
            float oyLo        = round(float(ctrlTex.sample(nearestClamp, float2(13.5f / ctrlW, 0.5f)).r) * 255.0f);
            float baseAlpha   = float(ctrlTex.sample(nearestClamp, float2(14.5f / ctrlW, 0.5f)).r);
            bool isOpaque     = float(ctrlTex.sample(nearestClamp, float2(15.5f / ctrlW, 0.5f)).r) > 0.5f;
            float normalScale = float(ctrlTex.sample(nearestClamp, float2(16.5f / ctrlW, 0.5f)).r) * 4.0f;
            float emissiveStr = max(float(ctrlTex.sample(nearestClamp, float2(17.5f / ctrlW, 0.5f)).r) * 16.0f, 0.0f);
            float rimLightMix = clamp(float(ctrlTex.sample(nearestClamp, float2(18.5f / ctrlW, 0.5f)).r), 0.0f, 1.0f);

            float2 uvScale = float2(((sxHi * 256.0f + sxLo) / 65536.0f) * 4.0f, ((syHi * 256.0f + syLo) / 65536.0f) * 4.0f);
            float2 uvOffset = float2((((oxHi * 256.0f + oxLo) / 65536.0f) - 0.5f) * 4.0f, (((oyHi * 256.0f + oyLo) / 65536.0f) - 0.5f) * 4.0f);
            float2 baseUV = (float2(gid) / 1024.0f) * uvScale + uvOffset;

            half4 maskSample = aoTex.sample(texSampler, baseUV);
            float2 uv = mtoonAnimateUV_old(baseUV, animParams.w, animParams.x, animParams.y, animParams.z, float(maskSample.b));
            half4 shiftSample = aoTex.sample(texSampler, uv);
            float shiftDelta = float(shiftSample.g) - float(shiftSample.r);

            float3 rgb = float3(ctrlLx + ctrlCr + shiftDelta, ctrlLy + ctrlCg + normalScale, ctrlLz + ctrlCb + emissiveStr + rimLightMix);
            outTex.write(half4(half3(rgb), half(isOpaque ? 1.0f : baseAlpha)), gid);
        }

        kernel void bench_new_7reads_rgb(
            texture2d<half, access::sample> ctrlTex [[texture(0)]],
            texture2d<half, access::sample> aoTex   [[texture(1)]],
            texture2d<half, access::write>  outTex  [[texture(2)]],
            constant float4 &animParams             [[buffer(0)]],
            uint2 gid                               [[thread_position_in_grid]]
        ) {
            constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear);

            float3 px0 = float3(ctrlTex.read(uint2(0, 0)).rgb);
            float3 px1 = float3(ctrlTex.read(uint2(1, 0)).rgb);
            float3 px2 = round(float3(ctrlTex.read(uint2(2, 0)).rgb) * 255.0f);
            float3 px3 = round(float3(ctrlTex.read(uint2(3, 0)).rgb) * 255.0f);
            float3 px4 = float3(ctrlTex.read(uint2(4, 0)).rgb);
            float3 px5 = float3(ctrlTex.read(uint2(5, 0)).rgb);
            float3 px6 = float3(ctrlTex.read(uint2(6, 0)).rgb);

            float oyHi = round(px4.x * 255.0f);
            float oyLo = round(px4.y * 255.0f);
            float baseAlpha = px4.z;
            bool isOpaque = px5.x > 0.5f;
            float normalScale = px5.y * 4.0f;
            float emissiveStr = max(px5.z * 16.0f, 0.0f);
            float rimLightMix = clamp(px6.x, 0.0f, 1.0f);

            float2 uvScale = float2(((px2.x * 256.0f + px2.y) / 65536.0f) * 4.0f, ((px2.z * 256.0f + px3.x) / 65536.0f) * 4.0f);
            float2 uvOffset = float2((((px3.y * 256.0f + px3.z) / 65536.0f) - 0.5f) * 4.0f, (((oyHi * 256.0f + oyLo) / 65536.0f) - 0.5f) * 4.0f);
            float2 baseUV = (float2(gid) / 1024.0f) * uvScale + uvOffset;

            half4 auxSample = aoTex.sample(texSampler, baseUV);
            float shiftDelta;
            if (animParams.x != 0.0f || animParams.y != 0.0f || animParams.z != 0.0f) {
                float2 uv = mtoonAnimateUV_old(baseUV, animParams.w, animParams.x, animParams.y, animParams.z, float(auxSample.b));
                half4 shiftSample = aoTex.sample(texSampler, uv);
                shiftDelta = float(shiftSample.g) - float(shiftSample.r);
            } else {
                shiftDelta = float(auxSample.g) - float(auxSample.r);
            }

            float3 rgb = float3(px0.x + px1.x + shiftDelta, px0.y + px1.y + normalScale, px0.z + px1.z + emissiveStr + rimLightMix);
            outTex.write(half4(half3(rgb), half(isOpaque ? 1.0f : baseAlpha)), gid);
        }
        """

        let library = try device.makeLibrary(source: shaderSource, options: nil)
        let oldPipe = try device.makeComputePipelineState(function: try #require(library.makeFunction(name: "bench_old_19samples")))
        let newPipe = try device.makeComputePipelineState(function: try #require(library.makeFunction(name: "bench_new_7reads_rgb")))

        let dir = SIMD3<Float>(0.45, 0.75, 0.50)
        let color = SIMD3<Float>(1.0, 0.9, 0.8)
        let uvScale = SIMD2<Float>(1.0, 1.0)
        let uvOffset = SIMD2<Float>(0.0, 0.0)
        let newBytes = VRMMaterialHelpers.encodeMToonControlBytes(
            direction: dir,
            color: color,
            uvScale: uvScale,
            uvOffset: uvOffset,
            baseAlpha: 0.85,
            isOpaque: false,
            normalScale: 1.5,
            emissiveStrength: 2.0,
            rimLightingMix: 0.75
        )
        // Reconstruct the exact 20x1 old bytes from the same encoded scalars
        let scalars: [UInt8] = [
            newBytes[0], newBytes[1], newBytes[2],
            newBytes[4], newBytes[5], newBytes[6],
            newBytes[8], newBytes[9], newBytes[10], newBytes[12],
            newBytes[13], newBytes[14], newBytes[16], newBytes[17],
            newBytes[18], newBytes[20], newBytes[21], newBytes[22], newBytes[24], 0,
        ]
        var oldBytes = [UInt8]()
        for v in scalars { oldBytes.append(contentsOf: [v, v, v, 255]) }

        let oldDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 20, height: 1, mipmapped: false)
        oldDesc.usage = .shaderRead
        let oldCtrl = try #require(device.makeTexture(descriptor: oldDesc))
        oldCtrl.replace(region: MTLRegionMake2D(0, 0, 20, 1), mipmapLevel: 0, withBytes: oldBytes, bytesPerRow: 20 * 4)

        let newDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 7, height: 1, mipmapped: false)
        newDesc.usage = .shaderRead
        let newCtrl = try #require(device.makeTexture(descriptor: newDesc))
        newCtrl.replace(region: MTLRegionMake2D(0, 0, 7, 1), mipmapLevel: 0, withBytes: newBytes, bytesPerRow: 7 * 4)

        let aoDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false)
        aoDesc.usage = .shaderRead
        let aoTex = try #require(device.makeTexture(descriptor: aoDesc))
        let aoBytes = [UInt8](repeating: 128, count: 64 * 64 * 4)
        aoTex.replace(region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: aoBytes, bytesPerRow: 64 * 4)

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1024, height: 1024, mipmapped: false)
        outDesc.usage = [.shaderWrite, .shaderRead]
        let outOld = try #require(device.makeTexture(descriptor: outDesc))
        let outNew = try #require(device.makeTexture(descriptor: outDesc))

        func runKernel(_ pipeline: MTLComputePipelineState, ctrl: any MTLTexture, out: any MTLTexture, anim: SIMD4<Float>, passes: Int) -> Double {
            var animVar = anim
            let cmd = queue.makeCommandBuffer()!
            let enc = cmd.makeComputeCommandEncoder()!
            enc.setComputePipelineState(pipeline)
            enc.setTexture(ctrl, index: 0)
            enc.setTexture(aoTex, index: 1)
            enc.setTexture(out, index: 2)
            enc.setBytes(&animVar, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            let tg = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: 1024, height: 1024, depth: 1)
            for _ in 0..<passes {
                enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
            }
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000.0
        }

        _ = runKernel(oldPipe, ctrl: oldCtrl, out: outOld, anim: .zero, passes: 5)
        _ = runKernel(newPipe, ctrl: newCtrl, out: outNew, anim: .zero, passes: 5)

        let passes = 50
        let oldMs = runKernel(oldPipe, ctrl: oldCtrl, out: outOld, anim: .zero, passes: passes)
        let newMs = runKernel(newPipe, ctrl: newCtrl, out: outNew, anim: .zero, passes: passes)
        print(String(format: "[BENCH][GPU] 1024x1024 x%d (static UV): old(19 samples)=%.3f ms, new(7 RGB reads)=%.3f ms (%.2fx faster)", passes, oldMs, newMs, oldMs / max(newMs, 1e-6)))

        var pixelOld = [Float16](repeating: 0, count: 4)
        var pixelNew = [Float16](repeating: 0, count: 4)
        outOld.getBytes(&pixelOld, bytesPerRow: 8, from: MTLRegionMake2D(512, 512, 1, 1), mipmapLevel: 0)
        outNew.getBytes(&pixelNew, bytesPerRow: 8, from: MTLRegionMake2D(512, 512, 1, 1), mipmapLevel: 0)
        for c in 0..<4 {
            #expect(abs(Float(pixelOld[c]) - Float(pixelNew[c])) < 1e-3)
        }
    }
}
#endif
