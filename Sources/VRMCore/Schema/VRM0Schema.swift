import Foundation

// MARK: - VRM 0.x Root Extension

public struct VRM0Extension: Sendable, Equatable, Codable {
    public let exporterVersion: String?
    public let specVersion: String?
    public let meta: VRM0Meta?
    public let humanoid: VRM0Humanoid?
    public let firstPerson: VRM0FirstPerson?
    public let blendShapeMaster: VRM0BlendShapeMaster?
    public let secondaryAnimation: VRM0SecondaryAnimation?
    public let materialProperties: [VRM0MaterialProperty]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exporterVersion = try c.decodeIfPresent(String.self, forKey: .exporterVersion)
        specVersion = try c.decodeIfPresent(String.self, forKey: .specVersion)
        meta = try c.decodeIfPresent(VRM0Meta.self, forKey: .meta)
        humanoid = try c.decodeIfPresent(VRM0Humanoid.self, forKey: .humanoid)
        firstPerson = try c.decodeIfPresent(VRM0FirstPerson.self, forKey: .firstPerson)
        blendShapeMaster = try c.decodeIfPresent(VRM0BlendShapeMaster.self, forKey: .blendShapeMaster)
        secondaryAnimation = try c.decodeIfPresent(VRM0SecondaryAnimation.self, forKey: .secondaryAnimation)
        materialProperties = try c.decodeIfPresent([VRM0MaterialProperty].self, forKey: .materialProperties) ?? []
    }
}

public struct VRM0Vector3: Sendable, Equatable, Codable {
    public let x: Float
    public let y: Float
    public let z: Float

    public var simd: SIMD3<Float> { SIMD3<Float>(x, y, z) }
}

public struct VRM0Meta: Sendable, Equatable, Codable {
    public let title: String?
    public let version: String?
    public let author: String?
    public let contactInformation: String?
    public let reference: String?
    public let texture: Int?
    public let allowedUserName: String?
    public let violentUssageName: String?
    public let sexualUssageName: String?
    public let commercialUssageName: String?
    public let otherPermissionUrl: String?
    public let licenseName: String?
    public let otherLicenseUrl: String?
}

public struct VRM0Humanoid: Sendable, Equatable, Codable {
    public let humanBones: [VRM0HumanBone]
    public let armStretch: Float?
    public let legStretch: Float?
    public let upperArmTwist: Float?
    public let lowerArmTwist: Float?
    public let upperLegTwist: Float?
    public let lowerLegTwist: Float?
    public let feetSpacing: Float?
    public let hasTranslationDoF: Bool?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        humanBones = try c.decodeIfPresent([VRM0HumanBone].self, forKey: .humanBones) ?? []
        armStretch = try c.decodeIfPresent(Float.self, forKey: .armStretch)
        legStretch = try c.decodeIfPresent(Float.self, forKey: .legStretch)
        upperArmTwist = try c.decodeIfPresent(Float.self, forKey: .upperArmTwist)
        lowerArmTwist = try c.decodeIfPresent(Float.self, forKey: .lowerArmTwist)
        upperLegTwist = try c.decodeIfPresent(Float.self, forKey: .upperLegTwist)
        lowerLegTwist = try c.decodeIfPresent(Float.self, forKey: .lowerLegTwist)
        feetSpacing = try c.decodeIfPresent(Float.self, forKey: .feetSpacing)
        hasTranslationDoF = try c.decodeIfPresent(Bool.self, forKey: .hasTranslationDoF)
    }
}

public struct VRM0HumanBone: Sendable, Equatable, Codable {
    public let bone: String
    public let node: Int
    public let useDefaultValues: Bool?
}

public struct VRM0FirstPerson: Sendable, Equatable, Codable {
    public let firstPersonBone: Int?
    public let firstPersonBoneOffset: VRM0Vector3?
    public let meshAnnotations: [VRM0MeshAnnotation]
    public let lookAtTypeName: String?
    public let lookAtHorizontalInner: VRM0DegreeMap?
    public let lookAtHorizontalOuter: VRM0DegreeMap?
    public let lookAtVerticalDown: VRM0DegreeMap?
    public let lookAtVerticalUp: VRM0DegreeMap?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        firstPersonBone = try c.decodeIfPresent(Int.self, forKey: .firstPersonBone)
        firstPersonBoneOffset = try c.decodeIfPresent(VRM0Vector3.self, forKey: .firstPersonBoneOffset)
        meshAnnotations = try c.decodeIfPresent([VRM0MeshAnnotation].self, forKey: .meshAnnotations) ?? []
        lookAtTypeName = try c.decodeIfPresent(String.self, forKey: .lookAtTypeName)
        lookAtHorizontalInner = try c.decodeIfPresent(VRM0DegreeMap.self, forKey: .lookAtHorizontalInner)
        lookAtHorizontalOuter = try c.decodeIfPresent(VRM0DegreeMap.self, forKey: .lookAtHorizontalOuter)
        lookAtVerticalDown = try c.decodeIfPresent(VRM0DegreeMap.self, forKey: .lookAtVerticalDown)
        lookAtVerticalUp = try c.decodeIfPresent(VRM0DegreeMap.self, forKey: .lookAtVerticalUp)
    }
}

public struct VRM0MeshAnnotation: Sendable, Equatable, Codable {
    public let mesh: Int
    public let firstPersonFlag: String?
}

public struct VRM0DegreeMap: Sendable, Equatable, Codable {
    public let curve: [Float]?
    public let xRange: Float?
    public let yRange: Float?
}

public struct VRM0BlendShapeMaster: Sendable, Equatable, Codable {
    public let blendShapeGroups: [VRM0BlendShapeGroup]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blendShapeGroups = try c.decodeIfPresent([VRM0BlendShapeGroup].self, forKey: .blendShapeGroups) ?? []
    }
}

public struct VRM0BlendShapeGroup: Sendable, Equatable, Codable {
    public let name: String?
    public let presetName: String?
    public let binds: [VRM0BlendShapeBind]
    public let materialValues: [VRM0MaterialValueBind]
    public let isBinary: Bool?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        presetName = try c.decodeIfPresent(String.self, forKey: .presetName)
        binds = try c.decodeIfPresent([VRM0BlendShapeBind].self, forKey: .binds) ?? []
        materialValues = try c.decodeIfPresent([VRM0MaterialValueBind].self, forKey: .materialValues) ?? []
        isBinary = try c.decodeIfPresent(Bool.self, forKey: .isBinary)
    }
}

public struct VRM0BlendShapeBind: Sendable, Equatable, Codable {
    public let mesh: Int
    public let index: Int
    /// Note: VRM 0.x stores morph weight in `[0, 100]` instead of `[0, 1]`.
    public let weight: Float
}

public struct VRM0MaterialValueBind: Sendable, Equatable, Codable {
    public let materialName: String
    public let propertyName: String
    public let targetValue: [Float]
}

public struct VRM0SecondaryAnimation: Sendable, Equatable, Codable {
    public let boneGroups: [VRM0SpringBoneGroup]
    public let colliderGroups: [VRM0ColliderGroup]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        boneGroups = try c.decodeIfPresent([VRM0SpringBoneGroup].self, forKey: .boneGroups) ?? []
        colliderGroups = try c.decodeIfPresent([VRM0ColliderGroup].self, forKey: .colliderGroups) ?? []
    }
}

public struct VRM0SpringBoneGroup: Sendable, Equatable, Codable {
    public let comment: String?
    /// VRM 0.x spec deliberately uses the spelling `"stiffiness"`.
    public let stiffiness: Float?
    public let gravityPower: Float?
    public let gravityDir: VRM0Vector3?
    public let dragForce: Float?
    public let center: Int?
    public let hitRadius: Float?
    public let bones: [Int]
    public let colliderGroups: [Int]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
        stiffiness = try c.decodeIfPresent(Float.self, forKey: .stiffiness)
        gravityPower = try c.decodeIfPresent(Float.self, forKey: .gravityPower)
        gravityDir = try c.decodeIfPresent(VRM0Vector3.self, forKey: .gravityDir)
        dragForce = try c.decodeIfPresent(Float.self, forKey: .dragForce)
        center = try c.decodeIfPresent(Int.self, forKey: .center)
        hitRadius = try c.decodeIfPresent(Float.self, forKey: .hitRadius)
        bones = try c.decodeIfPresent([Int].self, forKey: .bones) ?? []
        colliderGroups = try c.decodeIfPresent([Int].self, forKey: .colliderGroups) ?? []
    }
}

public struct VRM0ColliderGroup: Sendable, Equatable, Codable {
    public let node: Int?
    public let colliders: [VRM0Collider]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        node = try c.decodeIfPresent(Int.self, forKey: .node)
        colliders = try c.decodeIfPresent([VRM0Collider].self, forKey: .colliders) ?? []
    }
}

public struct VRM0Collider: Sendable, Equatable, Codable {
    public let offset: VRM0Vector3?
    public let radius: Float?
}

public struct VRM0MaterialProperty: Sendable, Equatable, Codable {
    public let name: String?
    public let shader: String?
    public let renderQueue: Int?
    public let floatProperties: [String: Float]
    public let vectorProperties: [String: [Float]]
    public let textureProperties: [String: Int]
    public let keywordMap: [String: Bool]
    public let tagMap: [String: String]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        shader = try c.decodeIfPresent(String.self, forKey: .shader)
        renderQueue = try c.decodeIfPresent(Int.self, forKey: .renderQueue)
        floatProperties = try c.decodeIfPresent([String: Float].self, forKey: .floatProperties) ?? [:]
        vectorProperties = try c.decodeIfPresent([String: [Float]].self, forKey: .vectorProperties) ?? [:]
        textureProperties = try c.decodeIfPresent([String: Int].self, forKey: .textureProperties) ?? [:]
        keywordMap = try c.decodeIfPresent([String: Bool].self, forKey: .keywordMap) ?? [:]
        tagMap = try c.decodeIfPresent([String: String].self, forKey: .tagMap) ?? [:]
    }
}
