import Foundation
import Testing
@testable import VRMCore

@Suite("VRMNodeGraph & VRMExpressionRuntime Tests")
struct VRMExpressionRuntimeTests {
    @Test func nodeGraphComputesHierarchicalWorldTransforms() {
        // Root at (1, 0, 0) rotated +90 deg Y, Child at local (0, 0, 2)
        // World position of child should be (1, 0, 0) + R_y(90)*(0,0,2) = (3, 0, 0)
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(1, 0, 0), rotation: VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))),
                VRMTransform(translation: SIMD3<Float>(0, 0, 2)),
            ],
            parents: [nil, 0],
            children: [[1], []]
        )
        graph.updateWorldTransforms()
        let childWorldPos = graph.worldPosition(of: 1)
        #expect(abs(childWorldPos.x - 3.0) < 1e-4)
        #expect(abs(childWorldPos.y - 0.0) < 1e-4)
        #expect(abs(childWorldPos.z - 0.0) < 1e-4)
    }

    @Test func expressionRuntimeAppliesBinaryQuantizationAndMorphAccumulation() {
        let expressions: [VRMExpressionKey: VRMExpression] = [
            .preset(.happy): VRMExpression(
                morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 1, weight: 0.8)]
            ),
            .preset(.blink): VRMExpression(
                morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 2, weight: 1.0)],
                isBinary: true
            ),
        ]

        var runtime = VRMExpressionRuntime(expressions: expressions)
        runtime.setWeight(0.5, for: .preset(.happy))
        runtime.setWeight(0.4, for: .preset(.blink)) // < 0.5 -> 0.0 when binary
        let eval1 = runtime.evaluate()
        #expect(abs((eval1.morphWeights[VRMMorphTargetKey(node: 0, index: 1)] ?? 0) - 0.4) < 1e-5)
        #expect((eval1.morphWeights[VRMMorphTargetKey(node: 0, index: 2)] ?? 0) == 0.0)

        runtime.setWeight(0.6, for: .preset(.blink)) // > 0.5 -> 1.0 when binary
        let eval2 = runtime.evaluate()
        #expect((eval2.morphWeights[VRMMorphTargetKey(node: 0, index: 2)] ?? 0) == 1.0)
    }

    @Test func expressionRuntimeHandlesOverrideBlinkBlockAndBlend() {
        let expressions: [VRMExpressionKey: VRMExpression] = [
            .preset(.happy): VRMExpression(
                morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 0, weight: 1.0)],
                overrideBlink: .block
            ),
            .preset(.surprised): VRMExpression(
                morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 1, weight: 1.0)],
                overrideMouth: .blend
            ),
            .preset(.blink): VRMExpression(
                morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 2, weight: 1.0)]
            ),
            .preset(.aa): VRMExpression(
                morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 3, weight: 1.0)]
            ),
        ]

        var runtime = VRMExpressionRuntime(expressions: expressions)
        runtime.setWeight(0.3, for: .preset(.happy))
        runtime.setWeight(1.0, for: .preset(.blink))
        runtime.setWeight(0.4, for: .preset(.surprised))
        runtime.setWeight(1.0, for: .preset(.aa))

        let result = runtime.evaluate()
        // happy has overrideBlink: .block and weight > 0 -> blink is blocked to 0
        #expect((result.morphWeights[VRMMorphTargetKey(node: 0, index: 2)] ?? 0) == 0.0)
        // surprised has overrideMouth: .blend with weight 0.4 -> aa is scaled by (1 - 0.4) = 0.6
        #expect(abs((result.morphWeights[VRMMorphTargetKey(node: 0, index: 3)] ?? 0) - 0.6) < 1e-5)
    }

    @Test func expressionRuntimeEvaluatesMaterialColorAndUVBindings() {
        let expressions: [VRMExpressionKey: VRMExpression] = [
            .custom("Blush"): VRMExpression(
                materialColorBinds: [
                    VRMMaterialColorBind(material: 0, type: .color, targetValue: SIMD4<Float>(1, 0.2, 0.2, 1))
                ],
                textureTransformBinds: [
                    VRMTextureTransformBind(material: 0, scale: SIMD2<Float>(1, 1), offset: SIMD2<Float>(0.5, 0.0))
                ]
            )
        ]

        var runtime = VRMExpressionRuntime(expressions: expressions)
        runtime.setWeight(0.5, for: .custom("Blush"))
        let result = runtime.evaluate()

        #expect(result.materialColorOverrides.count == 1)
        #expect(result.materialColorOverrides[0].weight == 0.5)
        #expect(result.textureTransformOverrides[0]?.offset.x == 0.25)
    }

    @Test func expressionRuntimeHandlesDuplicatedMaterialColorAndUVBindings() {
        // Mirrors UniVRM10 ExpressionTests (DuplicatedMaterialColorBindings / DuplicatedMaterialUVBindings)
        let expressions: [VRMExpressionKey: VRMExpression] = [
            .preset(.aa): VRMExpression(
                materialColorBinds: [
                    VRMMaterialColorBind(material: 0, type: .color, targetValue: SIMD4<Float>(1, 0, 0, 1)),
                    VRMMaterialColorBind(material: 0, type: .color, targetValue: SIMD4<Float>(0, 1, 0, 1)),
                ],
                textureTransformBinds: [
                    VRMTextureTransformBind(material: 0, scale: SIMD2<Float>(1, 1), offset: SIMD2<Float>(0.2, 0.0)),
                    VRMTextureTransformBind(material: 0, scale: SIMD2<Float>(1, 1), offset: SIMD2<Float>(0.1, 0.0)),
                ]
            )
        ]

        var runtime = VRMExpressionRuntime(expressions: expressions)
        runtime.setWeight(1.0, for: .preset(.aa))
        let result = runtime.evaluate()

        #expect(result.materialColorOverrides.count == 2)
        #expect(abs((result.textureTransformOverrides[0]?.offset.x ?? 0) - 0.3) < 1e-5)
    }

    @Test func expressionRuntimeAppliesIsBinaryThresholdToTextureTransformBinds() {
        // Mirrors UniVRM10 ExpressionTests.TestIsBinaryUV
        let expressions: [VRMExpressionKey: VRMExpression] = [
            .preset(.lookLeft): VRMExpression(
                textureTransformBinds: [
                    VRMTextureTransformBind(material: 0, scale: SIMD2<Float>(1, 1), offset: SIMD2<Float>(0.33, 0.0))
                ],
                isBinary: true
            )
        ]

        var runtime = VRMExpressionRuntime(expressions: expressions)
        runtime.setWeight(0.5, for: .preset(.lookLeft)) // <= 0.5 -> quantized to 0
        let below = runtime.evaluate()
        #expect(below.textureTransformOverrides[0] == nil)

        runtime.setWeight(0.51, for: .preset(.lookLeft)) // > 0.5 -> quantized to 1
        let above = runtime.evaluate()
        #expect(abs((above.textureTransformOverrides[0]?.offset.x ?? 0) - 0.33) < 1e-5)
    }
}
