import Foundation
import Testing
@testable import VRMGLTF

@Suite("GLBWriter, GLTFAnimation & Data URI Buffer Tests")
struct GLBWriterAndAnimationTests {
    @Test func glbWriterProducesValidRoundTrippableGLB() throws {
        let json = Data(#"{"asset":{"version":"2.0"}}"#.utf8)
        let bin = Data([1, 2, 3, 4, 5]) // 5 bytes -> padded to 8
        let glb = GLBWriter.write(json: json, binary: bin)

        let parsed = try GLBParser.parse(glb)
        #expect(parsed.version == 2)
        let doc = try GLTFDocument.decode(from: parsed.jsonChunk)
        #expect(doc.asset.version == "2.0")
        #expect(parsed.binaryChunk?.count == 8)
        #expect(parsed.binaryChunk?.prefix(5) == bin)
    }

    @Test func decodesGLTFAnimationsWithDefaultLinearInterpolation() throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "animations": [
            {
              "name": "Wave",
              "channels": [
                { "sampler": 0, "target": { "node": 2, "path": "rotation" } },
                { "sampler": 1, "target": { "node": 5, "path": "translation" } }
              ],
              "samplers": [
                { "input": 0, "output": 1 },
                { "input": 0, "interpolation": "CUBICSPLINE", "output": 2 }
              ]
            }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        #expect(doc.animations.count == 1)
        let anim = doc.animations[0]
        #expect(anim.name == "Wave")
        #expect(anim.channels.count == 2)
        #expect(anim.channels[0].target.path == .rotation)
        #expect(anim.samplers[0].interpolation == .linear)
        #expect(anim.samplers[1].interpolation == .cubicSpline)
    }

    @Test func bufferReaderSupportsDataURIBuffers() throws {
        var floats = Data()
        for f: Float in [1.0, 2.0, 3.0] {
            var bits = f.bitPattern.littleEndian
            Swift.withUnsafeBytes(of: &bits) { floats.append(contentsOf: $0) }
        }
        let b64 = floats.base64EncodedString()
        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [
            { "uri": "data:application/octet-stream;base64,\(b64)", "byteLength": \(floats.count) }
          ],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": \(floats.count) }
          ],
          "accessors": [
            { "bufferView": 0, "componentType": 5126, "count": 1, "type": "VEC3" }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: nil)
        let vecs = try reader.readVec3(accessorIndex: 0)
        #expect(vecs == [SIMD3<Float>(1, 2, 3)])
    }
}
