import Foundation

/// Serializes JSON and optional binary payload into a spec-compliant GLB 2.0 container
/// (4-byte aligned JSON chunk padded with `0x20`, BIN chunk padded with `0x00`).
public enum GLBWriter {
    public static func write(json: Data, binary: Data? = nil) -> Data {
        var paddedJSON = json
        while paddedJSON.count % 4 != 0 {
            paddedJSON.append(0x20)
        }

        var paddedBIN: Data?
        if var bin = binary, !bin.isEmpty {
            while bin.count % 4 != 0 {
                bin.append(0x00)
            }
            paddedBIN = bin
        }

        var totalLength = 12 + 8 + paddedJSON.count
        if let bin = paddedBIN {
            totalLength += 8 + bin.count
        }

        var out = Data()
        out.reserveCapacity(totalLength)
        appendLE(&out, GLBParser.gltfMagic)
        appendLE(&out, GLBParser.supportedVersion)
        appendLE(&out, UInt32(totalLength))

        appendLE(&out, UInt32(paddedJSON.count))
        appendLE(&out, GLBParser.jsonChunkType)
        out.append(paddedJSON)

        if let bin = paddedBIN {
            appendLE(&out, UInt32(bin.count))
            appendLE(&out, GLBParser.binaryChunkType)
            out.append(bin)
        }

        return out
    }

    public static func write<T: Encodable>(document: T, binary: Data? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(document)
        return write(json: jsonData, binary: binary)
    }

    private static func appendLE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
