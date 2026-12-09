import Foundation

/// Errors thrown while reading binary data from glTF buffers, bufferViews, or accessors.
public enum GLTFBufferError: Error, Equatable, Sendable {
    case accessorOutOfBounds(Int)
    case bufferViewOutOfBounds(Int)
    case imageOutOfBounds(Int)
    case missingBinaryBuffer
    case byteRangeOutOfBounds(offset: Int, length: Int, bufferSize: Int)
    case unexpectedAccessorType(expected: GLTFAccessorType, actual: GLTFAccessorType)
    case unsupportedComponentType(GLTFComponentType)
    case invalidDataURI
    case missingImageSource(Int)
}

/// Parses base64-encoded `data:` URIs used by embedded glTF 2.0 buffers and images.
public enum GLTFDataURI {
    public struct Parsed: Sendable, Equatable {
        public let data: Data
        public let mimeType: String?

        public init(data: Data, mimeType: String?) {
            self.data = data
            self.mimeType = mimeType
        }
    }

    public static func decode(_ uri: String) throws(GLTFBufferError) -> Parsed {
        guard uri.hasPrefix("data:"),
              let commaIndex = uri.firstIndex(of: ",")
        else {
            throw .invalidDataURI
        }
        let header = uri[uri.index(uri.startIndex, offsetBy: 5)..<commaIndex]
        let rawMime = header.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
        let mime: String? = if let rawMime, !rawMime.isEmpty, rawMime != "base64" {
            String(rawMime)
        } else {
            nil
        }
        let payload = String(uri[uri.index(after: commaIndex)...])
        guard let decoded = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) else {
            throw .invalidDataURI
        }
        return Parsed(data: decoded, mimeType: mime)
    }
}

/// Safe, bounds-checked reader for glTF 2.0 binary buffers, accessors (including interleaved
/// `byteStride`, normalized integer types, and sparse accessors), and embedded images.
public struct GLTFBufferReader: Sendable {
    public let document: GLTFDocument
    public let binaryChunk: Data?

    public init(document: GLTFDocument, binaryChunk: Data?) {
        self.document = document
        self.binaryChunk = binaryChunk
    }

    // MARK: - Public Typed Readers

    public func readIndices(accessorIndex: Int) throws(GLTFBufferError) -> [UInt32] {
        let accessor = try getAccessor(accessorIndex)
        guard accessor.type == .scalar else {
            throw .unexpectedAccessorType(expected: .scalar, actual: accessor.type)
        }
        return try readUInt32Components(accessor: accessor)
    }

    public func readFloatScalars(accessorIndex: Int) throws(GLTFBufferError) -> [Float] {
        let accessor = try getAccessor(accessorIndex)
        guard accessor.type == .scalar else {
            throw .unexpectedAccessorType(expected: .scalar, actual: accessor.type)
        }
        return try readFloatComponents(accessor: accessor)
    }

    public func readVec2(accessorIndex: Int) throws(GLTFBufferError) -> [SIMD2<Float>] {
        let accessor = try getAccessor(accessorIndex)
        guard accessor.type == .vec2 else {
            throw .unexpectedAccessorType(expected: .vec2, actual: accessor.type)
        }
        let floats = try readFloatComponents(accessor: accessor)
        var result: [SIMD2<Float>] = []
        result.reserveCapacity(accessor.count)
        for i in 0..<accessor.count {
            let base = i * 2
            result.append(SIMD2<Float>(floats[base], floats[base + 1]))
        }
        return result
    }

    public func readVec3(accessorIndex: Int) throws(GLTFBufferError) -> [SIMD3<Float>] {
        let accessor = try getAccessor(accessorIndex)
        guard accessor.type == .vec3 else {
            throw .unexpectedAccessorType(expected: .vec3, actual: accessor.type)
        }
        let floats = try readFloatComponents(accessor: accessor)
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(accessor.count)
        for i in 0..<accessor.count {
            let base = i * 3
            result.append(SIMD3<Float>(floats[base], floats[base + 1], floats[base + 2]))
        }
        return result
    }

    /// Reads `COLOR_0` vertex colors supporting both `VEC3` (alpha = 1.0) and `VEC4` accessors.
    public func readColor0(accessorIndex: Int) throws(GLTFBufferError) -> [SIMD4<Float>] {
        let accessor = try getAccessor(accessorIndex)
        let floats = try readFloatComponents(accessor: accessor)
        switch accessor.type {
        case .vec4:
            var result: [SIMD4<Float>] = []
            result.reserveCapacity(accessor.count)
            for i in 0..<accessor.count {
                let b = i * 4
                result.append(SIMD4<Float>(floats[b], floats[b + 1], floats[b + 2], floats[b + 3]))
            }
            return result
        case .vec3:
            var result: [SIMD4<Float>] = []
            result.reserveCapacity(accessor.count)
            for i in 0..<accessor.count {
                let b = i * 3
                result.append(SIMD4<Float>(floats[b], floats[b + 1], floats[b + 2], 1.0))
            }
            return result
        default:
            throw .unexpectedAccessorType(expected: .vec4, actual: accessor.type)
        }
    }

    public func readVec4(accessorIndex: Int) throws(GLTFBufferError) -> [SIMD4<Float>] {
        let accessor = try getAccessor(accessorIndex)
        guard accessor.type == .vec4 else {
            throw .unexpectedAccessorType(expected: .vec4, actual: accessor.type)
        }
        let floats = try readFloatComponents(accessor: accessor)
        var result: [SIMD4<Float>] = []
        result.reserveCapacity(accessor.count)
        for i in 0..<accessor.count {
            let base = i * 4
            result.append(SIMD4<Float>(floats[base], floats[base + 1], floats[base + 2], floats[base + 3]))
        }
        return result
    }

    public func readJointIndices(accessorIndex: Int) throws(GLTFBufferError) -> [SIMD4<UInt16>] {
        let accessor = try getAccessor(accessorIndex)
        guard accessor.type == .vec4 else {
            throw .unexpectedAccessorType(expected: .vec4, actual: accessor.type)
        }
        let ints = try readUInt32Components(accessor: accessor)
        var result: [SIMD4<UInt16>] = []
        result.reserveCapacity(accessor.count)
        for i in 0..<accessor.count {
            let base = i * 4
            result.append(SIMD4<UInt16>(
                UInt16(clamping: ints[base]),
                UInt16(clamping: ints[base + 1]),
                UInt16(clamping: ints[base + 2]),
                UInt16(clamping: ints[base + 3])
            ))
        }
        return result
    }

    /// Reads `MAT4` accessors as arrays of 16 column-major `Float`s.
    public func readMat4(accessorIndex: Int) throws(GLTFBufferError) -> [[Float]] {
        let accessor = try getAccessor(accessorIndex)
        guard accessor.type == .mat4 else {
            throw .unexpectedAccessorType(expected: .mat4, actual: accessor.type)
        }
        let floats = try readFloatComponents(accessor: accessor)
        var result: [[Float]] = []
        result.reserveCapacity(accessor.count)
        for i in 0..<accessor.count {
            let base = i * 16
            result.append(Array(floats[base..<(base + 16)]))
        }
        return result
    }

    public func readImageData(imageIndex: Int) throws(GLTFBufferError) -> (data: Data, mimeType: String?) {
        guard imageIndex >= 0, imageIndex < document.images.count else {
            throw .imageOutOfBounds(imageIndex)
        }
        let image = document.images[imageIndex]
        if let bufferViewIndex = image.bufferView {
            let viewData = try readBufferViewSlice(bufferViewIndex)
            return (viewData, image.mimeType)
        }
        if let uri = image.uri, uri.hasPrefix("data:") {
            let parsed = try GLTFDataURI.decode(uri)
            return (parsed.data, parsed.mimeType ?? image.mimeType)
        }
        throw .missingImageSource(imageIndex)
    }

    // MARK: - Internal Extraction

    private func getAccessor(_ index: Int) throws(GLTFBufferError) -> GLTFAccessor {
        guard index >= 0, index < document.accessors.count else {
            throw .accessorOutOfBounds(index)
        }
        return document.accessors[index]
    }

    private func getBufferView(_ index: Int) throws(GLTFBufferError) -> GLTFBufferView {
        guard index >= 0, index < document.bufferViews.count else {
            throw .bufferViewOutOfBounds(index)
        }
        return document.bufferViews[index]
    }

    private func resolveBufferData(bufferIndex: Int) throws(GLTFBufferError) -> Data {
        if bufferIndex < 0 || (!document.buffers.isEmpty && bufferIndex >= document.buffers.count) {
            throw .missingBinaryBuffer
        }
        if bufferIndex < document.buffers.count, let uri = document.buffers[bufferIndex].uri {
            guard uri.hasPrefix("data:") else {
                throw .missingBinaryBuffer
            }
            return try GLTFDataURI.decode(uri).data
        }
        guard let bin = binaryChunk else {
            throw .missingBinaryBuffer
        }
        return bin
    }

    private func readBufferViewSlice(_ index: Int) throws(GLTFBufferError) -> Data {
        let view = try getBufferView(index)
        let bin = try resolveBufferData(bufferIndex: view.buffer)
        guard view.byteOffset >= 0, view.byteLength >= 0, view.byteOffset + view.byteLength <= bin.count else {
            throw .byteRangeOutOfBounds(offset: view.byteOffset, length: view.byteLength, bufferSize: bin.count)
        }
        let start = bin.startIndex + view.byteOffset
        return bin.subdata(in: start..<(start + view.byteLength))
    }

    private func readFloatComponents(accessor: GLTFAccessor) throws(GLTFBufferError) -> [Float] {
        let compCount = accessor.type.componentCount
        let compSize = accessor.componentType.byteSize
        var output = [Float](repeating: 0, count: accessor.count * compCount)

        if let bvIndex = accessor.bufferView {
            let bv = try getBufferView(bvIndex)
            let bin = try resolveBufferData(bufferIndex: bv.buffer)
            let stride = (bv.byteStride ?? 0) > 0 ? bv.byteStride! : (compCount * compSize)
            let startOffset = bv.byteOffset + accessor.byteOffset

            for i in 0..<accessor.count {
                let elemOffset = startOffset + i * stride
                let requiredEnd = elemOffset + compCount * compSize
                guard elemOffset >= 0, requiredEnd <= bin.count else {
                    throw .byteRangeOutOfBounds(offset: elemOffset, length: compCount * compSize, bufferSize: bin.count)
                }
                for c in 0..<compCount {
                    output[i * compCount + c] = readFloatValue(
                        bin,
                        at: elemOffset + c * compSize,
                        componentType: accessor.componentType,
                        normalized: accessor.normalized
                    )
                }
            }
        }

        // Apply sparse overrides if present
        if let sparse = accessor.sparse, sparse.count > 0 {
            let indices = try readSparseIndices(sparse.indices, count: sparse.count)
            let valuesView = try getBufferView(sparse.values.bufferView)
            let bin = try resolveBufferData(bufferIndex: valuesView.buffer)
            let valuesBase = valuesView.byteOffset + sparse.values.byteOffset
            let elemByteSize = compCount * compSize

            for s in 0..<sparse.count {
                let targetIndex = Int(indices[s])
                guard targetIndex >= 0, targetIndex < accessor.count else { continue }
                let srcOffset = valuesBase + s * elemByteSize
                guard srcOffset >= 0, srcOffset + elemByteSize <= bin.count else {
                    throw .byteRangeOutOfBounds(offset: srcOffset, length: elemByteSize, bufferSize: bin.count)
                }
                for c in 0..<compCount {
                    output[targetIndex * compCount + c] = readFloatValue(
                        bin,
                        at: srcOffset + c * compSize,
                        componentType: accessor.componentType,
                        normalized: accessor.normalized
                    )
                }
            }
        }

        return output
    }

    private func readUInt32Components(accessor: GLTFAccessor) throws(GLTFBufferError) -> [UInt32] {
        let compCount = accessor.type.componentCount
        let compSize = accessor.componentType.byteSize
        var output = [UInt32](repeating: 0, count: accessor.count * compCount)

        if let bvIndex = accessor.bufferView {
            let bv = try getBufferView(bvIndex)
            let bin = try resolveBufferData(bufferIndex: bv.buffer)
            let stride = (bv.byteStride ?? 0) > 0 ? bv.byteStride! : (compCount * compSize)
            let startOffset = bv.byteOffset + accessor.byteOffset

            for i in 0..<accessor.count {
                let elemOffset = startOffset + i * stride
                let requiredEnd = elemOffset + compCount * compSize
                guard elemOffset >= 0, requiredEnd <= bin.count else {
                    throw .byteRangeOutOfBounds(offset: elemOffset, length: compCount * compSize, bufferSize: bin.count)
                }
                for c in 0..<compCount {
                    output[i * compCount + c] = try readUInt32Value(
                        bin,
                        at: elemOffset + c * compSize,
                        componentType: accessor.componentType
                    )
                }
            }
        }

        // Apply sparse overrides if present
        if let sparse = accessor.sparse, sparse.count > 0 {
            let indices = try readSparseIndices(sparse.indices, count: sparse.count)
            let valuesView = try getBufferView(sparse.values.bufferView)
            let bin = try resolveBufferData(bufferIndex: valuesView.buffer)
            let valuesBase = valuesView.byteOffset + sparse.values.byteOffset
            let elemByteSize = compCount * compSize

            for s in 0..<sparse.count {
                let targetIndex = Int(indices[s])
                guard targetIndex >= 0, targetIndex < accessor.count else { continue }
                let srcOffset = valuesBase + s * elemByteSize
                guard srcOffset >= 0, srcOffset + elemByteSize <= bin.count else {
                    throw .byteRangeOutOfBounds(offset: srcOffset, length: elemByteSize, bufferSize: bin.count)
                }
                for c in 0..<compCount {
                    output[targetIndex * compCount + c] = try readUInt32Value(
                        bin,
                        at: srcOffset + c * compSize,
                        componentType: accessor.componentType
                    )
                }
            }
        }

        return output
    }

    private func readSparseIndices(_ indices: GLTFAccessorSparseIndices, count: Int) throws(GLTFBufferError) -> [UInt32] {
        let bv = try getBufferView(indices.bufferView)
        let bin = try resolveBufferData(bufferIndex: bv.buffer)
        let compSize = indices.componentType.byteSize
        let base = bv.byteOffset + indices.byteOffset
        var result: [UInt32] = []
        result.reserveCapacity(count)

        for i in 0..<count {
            let offset = base + i * compSize
            guard offset >= 0, offset + compSize <= bin.count else {
                throw .byteRangeOutOfBounds(offset: offset, length: compSize, bufferSize: bin.count)
            }
            result.append(try readUInt32Value(bin, at: offset, componentType: indices.componentType))
        }
        return result
    }

    private func readFloatValue(
        _ data: Data,
        at offset: Int,
        componentType: GLTFComponentType,
        normalized: Bool
    ) -> Float {
        let idx = data.startIndex + offset
        switch componentType {
        case .float:
            let bits = UInt32(data[idx])
                | (UInt32(data[idx + 1]) << 8)
                | (UInt32(data[idx + 2]) << 16)
                | (UInt32(data[idx + 3]) << 24)
            return Float(bitPattern: bits)
        case .byte:
            let v = Int8(bitPattern: data[idx])
            return normalized ? max(Float(v) / 127.0, -1.0) : Float(v)
        case .unsignedByte:
            let v = data[idx]
            return normalized ? Float(v) / 255.0 : Float(v)
        case .short:
            let raw = UInt16(data[idx]) | (UInt16(data[idx + 1]) << 8)
            let v = Int16(bitPattern: raw)
            return normalized ? max(Float(v) / 32767.0, -1.0) : Float(v)
        case .unsignedShort:
            let v = UInt16(data[idx]) | (UInt16(data[idx + 1]) << 8)
            return normalized ? Float(v) / 65535.0 : Float(v)
        case .unsignedInt:
            let v = UInt32(data[idx])
                | (UInt32(data[idx + 1]) << 8)
                | (UInt32(data[idx + 2]) << 16)
                | (UInt32(data[idx + 3]) << 24)
            return Float(v)
        }
    }

    private func readUInt32Value(
        _ data: Data,
        at offset: Int,
        componentType: GLTFComponentType
    ) throws(GLTFBufferError) -> UInt32 {
        let idx = data.startIndex + offset
        switch componentType {
        case .unsignedByte:
            return UInt32(data[idx])
        case .unsignedShort:
            return UInt32(UInt16(data[idx]) | (UInt16(data[idx + 1]) << 8))
        case .unsignedInt:
            return UInt32(data[idx])
                | (UInt32(data[idx + 1]) << 8)
                | (UInt32(data[idx + 2]) << 16)
                | (UInt32(data[idx + 3]) << 24)
        default:
            throw .unsupportedComponentType(componentType)
        }
    }
}
