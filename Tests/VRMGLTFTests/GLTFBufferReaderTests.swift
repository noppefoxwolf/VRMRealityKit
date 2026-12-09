import Foundation
import Testing
@testable import VRMGLTF

@Suite("GLTFBufferReader Tests")
struct GLTFBufferReaderTests {
    private func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendFloat(_ data: inout Data, _ value: Float) {
        appendLE(&data, value.bitPattern)
    }

    @Test func readsInterleavedVec3PositionsAndNormalizedWeights() throws {
        // Interleaved buffer: [pos.x, pos.y, pos.z (12B), weight0..3 as UBYTE normalized (4B)] = 16B stride
        var bin = Data()
        // Vertex 0
        appendFloat(&bin, 1.0); appendFloat(&bin, 2.0); appendFloat(&bin, 3.0)
        bin.append(contentsOf: [255, 0, 0, 0])
        // Vertex 1
        appendFloat(&bin, -4.0); appendFloat(&bin, 5.5); appendFloat(&bin, 0.25)
        bin.append(contentsOf: [128, 127, 0, 0])

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": \(bin.count), "byteStride": 16 }
          ],
          "accessors": [
            { "bufferView": 0, "byteOffset": 0, "componentType": 5126, "count": 2, "type": "VEC3" },
            { "bufferView": 0, "byteOffset": 12, "componentType": 5121, "normalized": true, "count": 2, "type": "VEC4" }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: bin)

        let positions = try reader.readVec3(accessorIndex: 0)
        #expect(positions == [SIMD3<Float>(1, 2, 3), SIMD3<Float>(-4, 5.5, 0.25)])

        let weights = try reader.readVec4(accessorIndex: 1)
        #expect(weights.count == 2)
        #expect(abs(weights[0].x - 1.0) < 1e-5)
        #expect(abs(weights[1].x - (128.0 / 255.0)) < 1e-5)
        #expect(abs(weights[1].y - (127.0 / 255.0)) < 1e-5)
    }

    @Test func readsSparseMorphTargetWithoutBaseBufferView() throws {
        // Common in VRM: morph target accessor has no bufferView (defaults to zeros) + sparse overrides
        var bin = Data()
        // bufferView 0: sparse indices [1, 3] as UNSIGNED_SHORT (4 bytes)
        appendLE(&bin, UInt16(1))
        appendLE(&bin, UInt16(3))
        // bufferView 1: sparse values (2 x VEC3 float = 24 bytes)
        appendFloat(&bin, 0.1); appendFloat(&bin, 0.2); appendFloat(&bin, 0.3)
        appendFloat(&bin, -0.5); appendFloat(&bin, 0.0); appendFloat(&bin, 1.0)

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": 4 },
            { "buffer": 0, "byteOffset": 4, "byteLength": 24 }
          ],
          "accessors": [
            {
              "componentType": 5126,
              "count": 4,
              "type": "VEC3",
              "sparse": {
                "count": 2,
                "indices": { "bufferView": 0, "byteOffset": 0, "componentType": 5123 },
                "values": { "bufferView": 1, "byteOffset": 0 }
              }
            }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: bin)

        let deltas = try reader.readVec3(accessorIndex: 0)
        #expect(deltas.count == 4)
        #expect(deltas[0] == SIMD3<Float>(0, 0, 0))
        #expect(deltas[1] == SIMD3<Float>(0.1, 0.2, 0.3))
        #expect(deltas[2] == SIMD3<Float>(0, 0, 0))
        #expect(deltas[3] == SIMD3<Float>(-0.5, 0.0, 1.0))
    }

    @Test func readsIndicesAndJointIndicesAcrossComponentTypes() throws {
        var bin = Data()
        // bufferView 0: 3 indices as UNSIGNED_SHORT
        appendLE(&bin, UInt16(0)); appendLE(&bin, UInt16(2)); appendLE(&bin, UInt16(1))
        // pad 2 bytes
        bin.append(contentsOf: [0, 0])
        // bufferView 1: 1 x JOINTS_0 as UNSIGNED_BYTE
        bin.append(contentsOf: [1, 4, 7, 0])

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": 6 },
            { "buffer": 0, "byteOffset": 8, "byteLength": 4 }
          ],
          "accessors": [
            { "bufferView": 0, "componentType": 5123, "count": 3, "type": "SCALAR" },
            { "bufferView": 1, "componentType": 5121, "count": 1, "type": "VEC4" }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: bin)

        let indices = try reader.readIndices(accessorIndex: 0)
        #expect(indices == [0, 2, 1])

        let joints = try reader.readJointIndices(accessorIndex: 1)
        #expect(joints == [SIMD4<UInt16>(1, 4, 7, 0)])
    }

    @Test func readsImageFromBufferViewAndDataURI() throws {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let base64 = pngBytes.base64EncodedString()

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": 4 }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": 4 }
          ],
          "images": [
            { "bufferView": 0, "mimeType": "image/png" },
            { "uri": "data:image/png;base64,\(base64)" }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: pngBytes)

        let img0 = try reader.readImageData(imageIndex: 0)
        #expect(img0.data == pngBytes)
        #expect(img0.mimeType == "image/png")

        let img1 = try reader.readImageData(imageIndex: 1)
        #expect(img1.data == pngBytes)
        #expect(img1.mimeType == "image/png")
    }

    @Test func treatsZeroByteStrideAsTightlyPackedAndReadsUInt32IndicesAndUInt16Joints() throws {
        var bin = Data()
        func appendFloat(_ f: Float) {
            var bits = f.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { bin.append(contentsOf: $0) }
        }
        func appendUInt16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { bin.append(contentsOf: $0) }
        }
        func appendUInt32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { bin.append(contentsOf: $0) }
        }

        // [0..24): 2x VEC3 float (24 bytes) with byteStride: 0
        appendFloat(1); appendFloat(2); appendFloat(3)
        appendFloat(4); appendFloat(5); appendFloat(6)
        // [24..36): 3x SCALAR UNSIGNED_INT (5125)
        appendUInt32(0); appendUInt32(1); appendUInt32(0)
        // [36..44): 1x VEC4 UNSIGNED_SHORT (5123)
        appendUInt16(0); appendUInt16(1); appendUInt16(0); appendUInt16(0)

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": 24, "byteStride": 0 },
            { "buffer": 0, "byteOffset": 24, "byteLength": 12 },
            { "buffer": 0, "byteOffset": 36, "byteLength": 8 }
          ],
          "accessors": [
            { "bufferView": 0, "componentType": 5126, "count": 2, "type": "VEC3" },
            { "bufferView": 1, "componentType": 5125, "count": 3, "type": "SCALAR" },
            { "bufferView": 2, "componentType": 5123, "count": 1, "type": "VEC4" }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: bin)

        let vecs = try reader.readVec3(accessorIndex: 0)
        #expect(vecs == [SIMD3<Float>(1, 2, 3), SIMD3<Float>(4, 5, 6)])
        #expect(try reader.readIndices(accessorIndex: 1) == [0, 1, 0])
        #expect(try reader.readJointIndices(accessorIndex: 2) == [SIMD4<UInt16>(0, 1, 0, 0)])
    }

    @Test func gltfDataURIDecodesValidAndRejectsInvalidURIs() throws {
        let payload = Data([0x01, 0x02, 0x03, 0x04])
        let b64 = payload.base64EncodedString()

        let withMime = try GLTFDataURI.decode("data:image/png;base64,\(b64)")
        #expect(withMime.data == payload)
        #expect(withMime.mimeType == "image/png")

        let withoutMime = try GLTFDataURI.decode("data:;base64,\(b64)")
        #expect(withoutMime.data == payload)
        #expect(withoutMime.mimeType == nil)

        let bareComma = try GLTFDataURI.decode("data:,\(b64)")
        #expect(bareComma.data == payload)
        #expect(bareComma.mimeType == nil)

        #expect(throws: GLTFBufferError.invalidDataURI) {
            _ = try GLTFDataURI.decode("https://example.com/model.bin")
        }
        #expect(throws: GLTFBufferError.invalidDataURI) {
            _ = try GLTFDataURI.decode("data:image/png;base64")
        }
        #expect(throws: GLTFBufferError.invalidDataURI) {
            _ = try GLTFDataURI.decode("data:image/png;base64,!!!not-base64!!!")
        }
    }

    @Test func readsCombinedBufferViewAndAccessorByteOffsetsAndNormalizedUVs() throws {
        // 4 bytes padding (bufferView.byteOffset=4) + 2 bytes padding (accessor.byteOffset=2)
        // followed by 2 normalized UInt16 VEC2 UVs at stride 6 (4 bytes data + 2 bytes pad)
        var bin = Data(repeating: 0xAA, count: 6)
        func appendUInt16LE(_ v: UInt16) {
            var le = v.littleEndian
            Swift.withUnsafeBytes(of: &le) { bin.append(contentsOf: $0) }
        }
        appendUInt16LE(0)
        appendUInt16LE(65535)
        bin.append(contentsOf: [0xBB, 0xCC])
        appendUInt16LE(32768)
        appendUInt16LE(16384)
        bin.append(contentsOf: [0xDD, 0xEE])

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 4, "byteLength": \(bin.count - 4), "byteStride": 6 }
          ],
          "accessors": [
            { "bufferView": 0, "byteOffset": 2, "componentType": 5123, "normalized": true, "count": 2, "type": "VEC2" }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: bin)
        let uvs = try reader.readVec2(accessorIndex: 0)
        #expect(uvs.count == 2)
        #expect(abs(uvs[0].x - 0.0) < 1e-5)
        #expect(abs(uvs[0].y - 1.0) < 1e-5)
        #expect(abs(uvs[1].x - (32768.0 / 65535.0)) < 1e-4)
        #expect(abs(uvs[1].y - (16384.0 / 65535.0)) < 1e-4)
    }

    @Test func readsNormalizedColor0Vec3AndMat4InverseBindMatrix() throws {
        var bin = Data()
        // Accessor 0: VEC3 UNSIGNED_BYTE normalized color [255, 128, 0]
        bin.append(contentsOf: [255, 128, 0, 0]) // padded to 4 bytes
        // Accessor 1: MAT4 identity
        let identity: [Float] = [
            1, 0, 0, 0,
            0, 1, 0, 0,
            0, 0, 1, 0,
            0, 0, 0, 1,
        ]
        for f in identity {
            var bits = f.bitPattern.littleEndian
            Swift.withUnsafeBytes(of: &bits) { bin.append(contentsOf: $0) }
        }

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": 4 },
            { "buffer": 0, "byteOffset": 4, "byteLength": 64 }
          ],
          "accessors": [
            { "bufferView": 0, "componentType": 5121, "normalized": true, "count": 1, "type": "VEC3" },
            { "bufferView": 1, "componentType": 5126, "count": 1, "type": "MAT4" }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: bin)
        let colors = try reader.readColor0(accessorIndex: 0)
        #expect(colors.count == 1)
        #expect(abs(colors[0].x - 1.0) < 1e-5)
        #expect(abs(colors[0].y - (128.0 / 255.0)) < 1e-4)
        #expect(abs(colors[0].z - 0.0) < 1e-5)
        #expect(colors[0].w == 1.0)

        let matrices = try reader.readMat4(accessorIndex: 1)
        #expect(matrices == [identity])
    }
}
