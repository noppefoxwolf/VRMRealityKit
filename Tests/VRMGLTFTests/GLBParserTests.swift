import Foundation
import Testing
@testable import VRMGLTF

enum GLBTestBuilder {
    static func makeGLB(
        json: String,
        binary: Data? = nil,
        magic: UInt32 = 0x46546C67,
        version: UInt32 = 2,
        extraChunks: [(type: UInt32, payload: Data)] = [],
        overrideTotalLength: UInt32? = nil
    ) -> Data {
        var jsonData = Data(json.utf8)
        // Pad JSON chunk to 4-byte boundary with spaces (0x20)
        while jsonData.count % 4 != 0 {
            jsonData.append(0x20)
        }

        var chunks: [(UInt32, Data)] = [(0x4E4F534A, jsonData)]
        if var bin = binary {
            // Pad BIN chunk to 4-byte boundary with zeros (0x00)
            while bin.count % 4 != 0 {
                bin.append(0x00)
            }
            chunks.append((0x004E4942, bin))
        }
        chunks.append(contentsOf: extraChunks)

        let chunksByteCount = chunks.reduce(0) { $0 + 8 + $1.1.count }
        let totalLength = overrideTotalLength ?? UInt32(12 + chunksByteCount)

        var out = Data()
        out.appendLittleEndian(magic)
        out.appendLittleEndian(version)
        out.appendLittleEndian(totalLength)

        for (type, payload) in chunks {
            out.appendLittleEndian(UInt32(payload.count))
            out.appendLittleEndian(type)
            out.append(payload)
        }
        return out
    }
}

private extension Data {
    mutating func appendLittleEndian(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}

@Suite("GLBParser Tests")
struct GLBParserTests {
    @Test func parsesValidGLBWithJSONAndBinaryChunks() throws {
        let json = #"{"asset":{"version":"2.0"}}"#
        let bin = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let glbData = GLBTestBuilder.makeGLB(json: json, binary: bin)

        let container = try GLBParser.parse(glbData)
        #expect(container.version == 2)
        #expect(String(data: container.jsonChunk, encoding: .utf8)?.trimmingCharacters(in: .whitespaces) == json)
        #expect(container.binaryChunk == bin)
    }

    @Test func parsesValidGLBWithoutBinaryChunk() throws {
        let json = #"{"asset":{"version":"2.0"}}"#
        let glbData = GLBTestBuilder.makeGLB(json: json, binary: nil)

        let container = try GLBParser.parse(glbData)
        #expect(container.version == 2)
        #expect(container.binaryChunk == nil)
    }

    @Test func ignoresUnknownSubsequentChunksPerSpec() throws {
        let json = #"{"asset":{"version":"2.0"}}"#
        let bin = Data([0xAA, 0xBB, 0xCC, 0xDD])
        let customPayload = Data([0x01, 0x02, 0x03, 0x04])
        let glbData = GLBTestBuilder.makeGLB(
            json: json,
            binary: bin,
            extraChunks: [(type: 0x54534554, payload: customPayload)]
        )

        let container = try GLBParser.parse(glbData)
        #expect(container.binaryChunk == bin)
    }

    @Test func rejectsDataShorterThanHeader() {
        let tooShort = Data([0x67, 0x6C, 0x54, 0x46])
        #expect(throws: GLBError.truncatedHeader) {
            _ = try GLBParser.parse(tooShort)
        }
    }

    @Test func rejectsInvalidMagic() {
        let badMagic = GLBTestBuilder.makeGLB(json: "{}", magic: 0x12345678)
        #expect(throws: GLBError.invalidMagic(0x12345678)) {
            _ = try GLBParser.parse(badMagic)
        }
    }

    @Test func rejectsUnsupportedVersion() {
        let v1 = GLBTestBuilder.makeGLB(json: "{}", version: 1)
        #expect(throws: GLBError.unsupportedVersion(1)) {
            _ = try GLBParser.parse(v1)
        }
    }

    @Test func rejectsLengthExceedingDataSize() {
        let glb = GLBTestBuilder.makeGLB(json: "{}", overrideTotalLength: 9999)
        #expect(throws: GLBError.lengthMismatch(declared: 9999, actual: glb.count)) {
            _ = try GLBParser.parse(glb)
        }
    }

    @Test func rejectsNonJSONFirstChunk() {
        var out = Data()
        func appendLE(_ v: UInt32) {
            var le = v.littleEndian
            Swift.withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        appendLE(0x46546C67)
        appendLE(2)
        appendLE(24)
        appendLE(4)
        appendLE(0x004E4942) // BIN first (invalid per glTF 2.0)
        out.append(contentsOf: [0, 0, 0, 0])

        #expect(throws: GLBError.missingJSONChunk) {
            _ = try GLBParser.parse(out)
        }
    }

    @Test func rejectsTruncatedBinaryChunkPayload() {
        let valid = GLBTestBuilder.makeGLB(json: "{}", binary: Data([1, 2, 3, 4, 5, 6, 7, 8]))
        // Cut off in the middle of the BIN chunk payload (keep header + JSON + BIN header + 2 bytes)
        let truncated = valid.prefix(valid.count - 6)
        do {
            _ = try GLBParser.parse(Data(truncated))
            Issue.record("Expected GLBError for truncated BIN chunk")
        } catch let error as GLBError {
            #expect(error == .lengthMismatch(declared: UInt32(valid.count), actual: truncated.count)
                || error == .truncatedChunkPayload(offset: valid.count - 16, declaredLength: 8, remaining: 2))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func rejectsHeaderOnlyGLBWithoutChunks() {
        var out = Data()
        func appendLE(_ v: UInt32) {
            var le = v.littleEndian
            Swift.withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        appendLE(0x46546C67)
        appendLE(2)
        appendLE(12)

        #expect(throws: GLBError.missingJSONChunk) {
            _ = try GLBParser.parse(out)
        }
    }
}
