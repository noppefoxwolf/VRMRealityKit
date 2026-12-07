import Foundation

/// Errors thrown while parsing a GLB (Binary glTF 2.0) container.
public enum GLBError: Error, Equatable, Sendable {
    case truncatedHeader
    case invalidMagic(UInt32)
    case unsupportedVersion(UInt32)
    case lengthMismatch(declared: UInt32, actual: Int)
    case missingJSONChunk
    case truncatedChunkHeader(offset: Int)
    case truncatedChunkPayload(offset: Int, declaredLength: UInt32, remaining: Int)
}

/// Represents the parsed binary container of a `.glb` / `.vrm` file.
public struct GLBContainer: Sendable, Equatable {
    public let version: UInt32
    public let jsonChunk: Data
    public let binaryChunk: Data?

    public init(version: UInt32, jsonChunk: Data, binaryChunk: Data?) {
        self.version = version
        self.jsonChunk = jsonChunk
        self.binaryChunk = binaryChunk
    }
}

/// Parses glTF 2.0 binary containers (`.glb` / `.vrm`) per the Khronos glTF 2.0 specification.
public enum GLBParser {
    public static let gltfMagic: UInt32 = 0x46546C67 // "glTF"
    public static let supportedVersion: UInt32 = 2
    public static let jsonChunkType: UInt32 = 0x4E4F534A // "JSON"
    public static let binaryChunkType: UInt32 = 0x004E4942 // "BIN\0"
    private static let headerSize = 12
    private static let chunkHeaderSize = 8

    public static func parse(_ data: Data) throws(GLBError) -> GLBContainer {
        guard data.count >= headerSize else {
            throw .truncatedHeader
        }

        let magic = readUInt32LE(data, at: 0)
        guard magic == gltfMagic else {
            throw .invalidMagic(magic)
        }

        let version = readUInt32LE(data, at: 4)
        guard version == supportedVersion else {
            throw .unsupportedVersion(version)
        }

        let declaredLength = readUInt32LE(data, at: 8)
        guard Int(declaredLength) <= data.count, Int(declaredLength) >= headerSize else {
            throw .lengthMismatch(declared: declaredLength, actual: data.count)
        }

        let limit = Int(declaredLength)
        var offset = headerSize
        var jsonChunk: Data?
        var binaryChunk: Data?
        var chunkIndex = 0

        while offset < limit {
            guard offset + chunkHeaderSize <= limit else {
                throw .truncatedChunkHeader(offset: offset)
            }

            let chunkLength = readUInt32LE(data, at: offset)
            let chunkType = readUInt32LE(data, at: offset + 4)
            offset += chunkHeaderSize

            let remaining = limit - offset
            guard Int(chunkLength) <= remaining else {
                throw .truncatedChunkPayload(
                    offset: offset,
                    declaredLength: chunkLength,
                    remaining: remaining
                )
            }

            let payloadEnd = offset + Int(chunkLength)
            if chunkIndex == 0 {
                guard chunkType == jsonChunkType else {
                    throw .missingJSONChunk
                }
                jsonChunk = data.subdata(in: offset..<payloadEnd)
            } else if chunkType == binaryChunkType && binaryChunk == nil {
                binaryChunk = data.subdata(in: offset..<payloadEnd)
            }
            // Per glTF 2.0 spec, unknown chunk types MUST be ignored.

            offset = payloadEnd
            chunkIndex += 1
        }

        guard let resolvedJSON = jsonChunk else {
            throw .missingJSONChunk
        }

        return GLBContainer(
            version: version,
            jsonChunk: resolvedJSON,
            binaryChunk: binaryChunk
        )
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[base + 1]) << 8
        let b2 = UInt32(data[base + 2]) << 16
        let b3 = UInt32(data[base + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
