import Foundation

/// Root glTF 2.0 JSON document.
public struct GLTFDocument: Sendable, Equatable, Codable {
    public let asset: GLTFAsset
    public let scene: Int?
    public let scenes: [GLTFScene]
    public let nodes: [GLTFNode]
    public let meshes: [GLTFMesh]
    public let materials: [GLTFMaterial]
    public let textures: [GLTFTexture]
    public let images: [GLTFImage]
    public let samplers: [GLTFSampler]
    public let buffers: [GLTFBuffer]
    public let bufferViews: [GLTFBufferView]
    public let accessors: [GLTFAccessor]
    public let skins: [GLTFSkin]
    public let animations: [GLTFAnimation]
    public let extensionsUsed: [String]
    public let extensionsRequired: [String]
    public let extensions: [String: GLTFJSONValue]?
    public let extras: GLTFJSONValue?

    enum CodingKeys: String, CodingKey {
        case asset, scene, scenes, nodes, meshes, materials, textures, images
        case samplers, buffers, bufferViews, accessors, skins, animations
        case extensionsUsed, extensionsRequired, extensions, extras
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asset = try c.decode(GLTFAsset.self, forKey: .asset)
        scene = try c.decodeIfPresent(Int.self, forKey: .scene)
        scenes = try c.decodeIfPresent([GLTFScene].self, forKey: .scenes) ?? []
        nodes = try c.decodeIfPresent([GLTFNode].self, forKey: .nodes) ?? []
        meshes = try c.decodeIfPresent([GLTFMesh].self, forKey: .meshes) ?? []
        materials = try c.decodeIfPresent([GLTFMaterial].self, forKey: .materials) ?? []
        textures = try c.decodeIfPresent([GLTFTexture].self, forKey: .textures) ?? []
        images = try c.decodeIfPresent([GLTFImage].self, forKey: .images) ?? []
        samplers = try c.decodeIfPresent([GLTFSampler].self, forKey: .samplers) ?? []
        buffers = try c.decodeIfPresent([GLTFBuffer].self, forKey: .buffers) ?? []
        bufferViews = try c.decodeIfPresent([GLTFBufferView].self, forKey: .bufferViews) ?? []
        accessors = try c.decodeIfPresent([GLTFAccessor].self, forKey: .accessors) ?? []
        skins = try c.decodeIfPresent([GLTFSkin].self, forKey: .skins) ?? []
        animations = try c.decodeIfPresent([GLTFAnimation].self, forKey: .animations) ?? []
        extensionsUsed = try c.decodeIfPresent([String].self, forKey: .extensionsUsed) ?? []
        extensionsRequired = try c.decodeIfPresent([String].self, forKey: .extensionsRequired) ?? []
        extensions = try c.decodeIfPresent([String: GLTFJSONValue].self, forKey: .extensions)
        extras = try c.decodeIfPresent(GLTFJSONValue.self, forKey: .extras)
    }

    public static func decode(from data: Data) throws -> GLTFDocument {
        try JSONDecoder().decode(GLTFDocument.self, from: data)
    }
}

public struct GLTFAsset: Sendable, Equatable, Codable {
    public let version: String
    public let minVersion: String?
    public let generator: String?
    public let copyright: String?
}

public struct GLTFScene: Sendable, Equatable, Codable {
    public let name: String?
    public let nodes: [Int]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        nodes = try c.decodeIfPresent([Int].self, forKey: .nodes) ?? []
    }
}

public struct GLTFNode: Sendable, Equatable, Codable {
    public let name: String?
    public let children: [Int]
    public let mesh: Int?
    public let skin: Int?
    public let matrix: [Float]?
    public let translation: [Float]?
    public let rotation: [Float]?
    public let scale: [Float]?
    public let weights: [Float]?
    public let extensions: [String: GLTFJSONValue]?
    public let extras: GLTFJSONValue?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        children = try c.decodeIfPresent([Int].self, forKey: .children) ?? []
        mesh = try c.decodeIfPresent(Int.self, forKey: .mesh)
        skin = try c.decodeIfPresent(Int.self, forKey: .skin)
        matrix = try c.decodeIfPresent([Float].self, forKey: .matrix)
        translation = try c.decodeIfPresent([Float].self, forKey: .translation)
        rotation = try c.decodeIfPresent([Float].self, forKey: .rotation)
        scale = try c.decodeIfPresent([Float].self, forKey: .scale)
        weights = try c.decodeIfPresent([Float].self, forKey: .weights)
        extensions = try c.decodeIfPresent([String: GLTFJSONValue].self, forKey: .extensions)
        extras = try c.decodeIfPresent(GLTFJSONValue.self, forKey: .extras)
    }
}

public struct GLTFMesh: Sendable, Equatable, Codable {
    public let name: String?
    public let primitives: [GLTFPrimitive]
    public let weights: [Float]
    public let extras: GLTFJSONValue?

    public var targetNames: [String] {
        guard case .array(let arr) = extras?["targetNames"] else {
            return []
        }
        return arr.compactMap { value in
            if case .string(let s) = value { return s }
            return nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        primitives = try c.decodeIfPresent([GLTFPrimitive].self, forKey: .primitives) ?? []
        weights = try c.decodeIfPresent([Float].self, forKey: .weights) ?? []
        extras = try c.decodeIfPresent(GLTFJSONValue.self, forKey: .extras)
    }
}

public enum GLTFPrimitiveMode: Int, Sendable, Equatable, Codable {
    case points = 0
    case lines = 1
    case lineLoop = 2
    case lineStrip = 3
    case triangles = 4
    case triangleStrip = 5
    case triangleFan = 6
}

public struct GLTFPrimitive: Sendable, Equatable, Codable {
    public let attributes: [String: Int]
    public let indices: Int?
    public let material: Int?
    public let mode: GLTFPrimitiveMode
    public let targets: [[String: Int]]
    public let extras: GLTFJSONValue?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attributes = try c.decode([String: Int].self, forKey: .attributes)
        indices = try c.decodeIfPresent(Int.self, forKey: .indices)
        material = try c.decodeIfPresent(Int.self, forKey: .material)
        mode = try c.decodeIfPresent(GLTFPrimitiveMode.self, forKey: .mode) ?? .triangles
        targets = try c.decodeIfPresent([[String: Int]].self, forKey: .targets) ?? []
        extras = try c.decodeIfPresent(GLTFJSONValue.self, forKey: .extras)
    }
}

public enum GLTFAlphaMode: String, Sendable, Equatable, Codable {
    case opaque = "OPAQUE"
    case mask = "MASK"
    case blend = "BLEND"
}

public struct GLTFTextureTransform: Sendable, Equatable, Codable {
    public let offset: [Float]
    public let rotation: Float
    public let scale: [Float]
    public let texCoord: Int?

    public init(
        offset: [Float] = [0, 0],
        rotation: Float = 0,
        scale: [Float] = [1, 1],
        texCoord: Int? = nil
    ) {
        self.offset = offset
        self.rotation = rotation
        self.scale = scale
        self.texCoord = texCoord
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offset = try c.decodeIfPresent([Float].self, forKey: .offset) ?? [0, 0]
        rotation = try c.decodeIfPresent(Float.self, forKey: .rotation) ?? 0
        scale = try c.decodeIfPresent([Float].self, forKey: .scale) ?? [1, 1]
        texCoord = try c.decodeIfPresent(Int.self, forKey: .texCoord)
    }
}

public struct GLTFTextureInfo: Sendable, Equatable, Codable {
    public let index: Int
    public let texCoord: Int
    public let extensions: [String: GLTFJSONValue]?

    public var textureTransform: GLTFTextureTransform? {
        try? extensions?["KHR_texture_transform"]?.decode(GLTFTextureTransform.self)
    }

    public init(index: Int, texCoord: Int = 0, extensions: [String: GLTFJSONValue]? = nil) {
        self.index = index
        self.texCoord = texCoord
        self.extensions = extensions
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        texCoord = try c.decodeIfPresent(Int.self, forKey: .texCoord) ?? 0
        extensions = try c.decodeIfPresent([String: GLTFJSONValue].self, forKey: .extensions)
    }
}

public struct GLTFNormalTextureInfo: Sendable, Equatable, Codable {
    public let index: Int
    public let texCoord: Int
    public let scale: Float
    public let extensions: [String: GLTFJSONValue]?

    public var textureTransform: GLTFTextureTransform? {
        try? extensions?["KHR_texture_transform"]?.decode(GLTFTextureTransform.self)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        texCoord = try c.decodeIfPresent(Int.self, forKey: .texCoord) ?? 0
        scale = try c.decodeIfPresent(Float.self, forKey: .scale) ?? 1.0
        extensions = try c.decodeIfPresent([String: GLTFJSONValue].self, forKey: .extensions)
    }
}

public struct GLTFOcclusionTextureInfo: Sendable, Equatable, Codable {
    public let index: Int
    public let texCoord: Int
    public let strength: Float
    public let extensions: [String: GLTFJSONValue]?

    public var textureTransform: GLTFTextureTransform? {
        try? extensions?["KHR_texture_transform"]?.decode(GLTFTextureTransform.self)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        texCoord = try c.decodeIfPresent(Int.self, forKey: .texCoord) ?? 0
        strength = try c.decodeIfPresent(Float.self, forKey: .strength) ?? 1.0
        extensions = try c.decodeIfPresent([String: GLTFJSONValue].self, forKey: .extensions)
    }
}

public struct GLTFPBRMetallicRoughness: Sendable, Equatable, Codable {
    public let baseColorFactor: [Float]
    public let baseColorTexture: GLTFTextureInfo?
    public let metallicFactor: Float
    public let roughnessFactor: Float
    public let metallicRoughnessTexture: GLTFTextureInfo?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseColorFactor = try c.decodeIfPresent([Float].self, forKey: .baseColorFactor) ?? [1, 1, 1, 1]
        baseColorTexture = try c.decodeIfPresent(GLTFTextureInfo.self, forKey: .baseColorTexture)
        metallicFactor = try c.decodeIfPresent(Float.self, forKey: .metallicFactor) ?? 1.0
        roughnessFactor = try c.decodeIfPresent(Float.self, forKey: .roughnessFactor) ?? 1.0
        metallicRoughnessTexture = try c.decodeIfPresent(GLTFTextureInfo.self, forKey: .metallicRoughnessTexture)
    }
}

public struct GLTFMaterial: Sendable, Equatable, Codable {
    public let name: String?
    public let pbrMetallicRoughness: GLTFPBRMetallicRoughness?
    public let normalTexture: GLTFNormalTextureInfo?
    public let occlusionTexture: GLTFOcclusionTextureInfo?
    public let emissiveTexture: GLTFTextureInfo?
    public let emissiveFactor: [Float]
    public let alphaMode: GLTFAlphaMode
    public let alphaCutoff: Float
    public let doubleSided: Bool
    public let extensions: [String: GLTFJSONValue]?
    public let extras: GLTFJSONValue?

    public var isUnlit: Bool {
        extensions?["KHR_materials_unlit"] != nil
    }

    public var emissiveStrength: Float {
        if case .object(let obj) = extensions?["KHR_materials_emissive_strength"] {
            if case .double(let d) = obj["emissiveStrength"] { return Float(d) }
            if case .int(let i) = obj["emissiveStrength"] { return Float(i) }
        }
        return 1.0
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        pbrMetallicRoughness = try c.decodeIfPresent(GLTFPBRMetallicRoughness.self, forKey: .pbrMetallicRoughness)
        normalTexture = try c.decodeIfPresent(GLTFNormalTextureInfo.self, forKey: .normalTexture)
        occlusionTexture = try c.decodeIfPresent(GLTFOcclusionTextureInfo.self, forKey: .occlusionTexture)
        emissiveTexture = try c.decodeIfPresent(GLTFTextureInfo.self, forKey: .emissiveTexture)
        emissiveFactor = try c.decodeIfPresent([Float].self, forKey: .emissiveFactor) ?? [0, 0, 0]
        alphaMode = try c.decodeIfPresent(GLTFAlphaMode.self, forKey: .alphaMode) ?? .opaque
        alphaCutoff = try c.decodeIfPresent(Float.self, forKey: .alphaCutoff) ?? 0.5
        doubleSided = try c.decodeIfPresent(Bool.self, forKey: .doubleSided) ?? false
        extensions = try c.decodeIfPresent([String: GLTFJSONValue].self, forKey: .extensions)
        extras = try c.decodeIfPresent(GLTFJSONValue.self, forKey: .extras)
    }
}

public struct GLTFTexture: Sendable, Equatable, Codable {
    public let sampler: Int?
    public let source: Int?
    public let name: String?
}

public struct GLTFImage: Sendable, Equatable, Codable {
    public let uri: String?
    public let mimeType: String?
    public let bufferView: Int?
    public let name: String?
}

public struct GLTFSampler: Sendable, Equatable, Codable {
    public let magFilter: Int?
    public let minFilter: Int?
    public let wrapS: Int
    public let wrapT: Int

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        magFilter = try c.decodeIfPresent(Int.self, forKey: .magFilter)
        minFilter = try c.decodeIfPresent(Int.self, forKey: .minFilter)
        wrapS = try c.decodeIfPresent(Int.self, forKey: .wrapS) ?? 10497 // REPEAT
        wrapT = try c.decodeIfPresent(Int.self, forKey: .wrapT) ?? 10497 // REPEAT
    }
}

public struct GLTFBuffer: Sendable, Equatable, Codable {
    public let uri: String?
    public let byteLength: Int
    public let name: String?
}

public struct GLTFBufferView: Sendable, Equatable, Codable {
    public let buffer: Int
    public let byteOffset: Int
    public let byteLength: Int
    public let byteStride: Int?
    public let target: Int?
    public let name: String?

    public init(
        buffer: Int,
        byteOffset: Int = 0,
        byteLength: Int,
        byteStride: Int? = nil,
        target: Int? = nil,
        name: String? = nil
    ) {
        self.buffer = buffer
        self.byteOffset = byteOffset
        self.byteLength = byteLength
        self.byteStride = byteStride
        self.target = target
        self.name = name
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        buffer = try c.decode(Int.self, forKey: .buffer)
        byteOffset = try c.decodeIfPresent(Int.self, forKey: .byteOffset) ?? 0
        byteLength = try c.decode(Int.self, forKey: .byteLength)
        byteStride = try c.decodeIfPresent(Int.self, forKey: .byteStride)
        target = try c.decodeIfPresent(Int.self, forKey: .target)
        name = try c.decodeIfPresent(String.self, forKey: .name)
    }
}

public enum GLTFComponentType: Int, Sendable, Equatable, Codable {
    case byte = 5120
    case unsignedByte = 5121
    case short = 5122
    case unsignedShort = 5123
    case unsignedInt = 5125
    case float = 5126

    public var byteSize: Int {
        switch self {
        case .byte, .unsignedByte: return 1
        case .short, .unsignedShort: return 2
        case .unsignedInt, .float: return 4
        }
    }
}

public enum GLTFAccessorType: String, Sendable, Equatable, Codable {
    case scalar = "SCALAR"
    case vec2 = "VEC2"
    case vec3 = "VEC3"
    case vec4 = "VEC4"
    case mat2 = "MAT2"
    case mat3 = "MAT3"
    case mat4 = "MAT4"

    public var componentCount: Int {
        switch self {
        case .scalar: return 1
        case .vec2: return 2
        case .vec3: return 3
        case .vec4, .mat2: return 4
        case .mat3: return 9
        case .mat4: return 16
        }
    }
}

public struct GLTFAccessorSparseIndices: Sendable, Equatable, Codable {
    public let bufferView: Int
    public let byteOffset: Int
    public let componentType: GLTFComponentType

    public init(bufferView: Int, byteOffset: Int = 0, componentType: GLTFComponentType) {
        self.bufferView = bufferView
        self.byteOffset = byteOffset
        self.componentType = componentType
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bufferView = try c.decode(Int.self, forKey: .bufferView)
        byteOffset = try c.decodeIfPresent(Int.self, forKey: .byteOffset) ?? 0
        componentType = try c.decode(GLTFComponentType.self, forKey: .componentType)
    }
}

public struct GLTFAccessorSparseValues: Sendable, Equatable, Codable {
    public let bufferView: Int
    public let byteOffset: Int

    public init(bufferView: Int, byteOffset: Int = 0) {
        self.bufferView = bufferView
        self.byteOffset = byteOffset
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bufferView = try c.decode(Int.self, forKey: .bufferView)
        byteOffset = try c.decodeIfPresent(Int.self, forKey: .byteOffset) ?? 0
    }
}

public struct GLTFAccessorSparse: Sendable, Equatable, Codable {
    public let count: Int
    public let indices: GLTFAccessorSparseIndices
    public let values: GLTFAccessorSparseValues

    public init(count: Int, indices: GLTFAccessorSparseIndices, values: GLTFAccessorSparseValues) {
        self.count = count
        self.indices = indices
        self.values = values
    }
}

public struct GLTFAccessor: Sendable, Equatable, Codable {
    public let bufferView: Int?
    public let byteOffset: Int
    public let componentType: GLTFComponentType
    public let normalized: Bool
    public let count: Int
    public let type: GLTFAccessorType
    public let min: [Float]?
    public let max: [Float]?
    public let sparse: GLTFAccessorSparse?
    public let name: String?

    public init(
        bufferView: Int? = nil,
        byteOffset: Int = 0,
        componentType: GLTFComponentType,
        normalized: Bool = false,
        count: Int,
        type: GLTFAccessorType,
        min: [Float]? = nil,
        max: [Float]? = nil,
        sparse: GLTFAccessorSparse? = nil,
        name: String? = nil
    ) {
        self.bufferView = bufferView
        self.byteOffset = byteOffset
        self.componentType = componentType
        self.normalized = normalized
        self.count = count
        self.type = type
        self.min = min
        self.max = max
        self.sparse = sparse
        self.name = name
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bufferView = try c.decodeIfPresent(Int.self, forKey: .bufferView)
        byteOffset = try c.decodeIfPresent(Int.self, forKey: .byteOffset) ?? 0
        componentType = try c.decode(GLTFComponentType.self, forKey: .componentType)
        normalized = try c.decodeIfPresent(Bool.self, forKey: .normalized) ?? false
        count = try c.decode(Int.self, forKey: .count)
        type = try c.decode(GLTFAccessorType.self, forKey: .type)
        min = try c.decodeIfPresent([Float].self, forKey: .min)
        max = try c.decodeIfPresent([Float].self, forKey: .max)
        sparse = try c.decodeIfPresent(GLTFAccessorSparse.self, forKey: .sparse)
        name = try c.decodeIfPresent(String.self, forKey: .name)
    }
}

public struct GLTFSkin: Sendable, Equatable, Codable {
    public let name: String?
    public let inverseBindMatrices: Int?
    public let skeleton: Int?
    public let joints: [Int]
}
