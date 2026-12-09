import Foundation
import VRMGLTF

// MARK: - VRMC_vrm (1.0)

public struct VRM1Extension: Sendable, Equatable, Codable {
    public let specVersion: String
    public let meta: VRM1Meta
    public let humanoid: VRM1Humanoid
    public let firstPerson: VRM1FirstPerson?
    public let lookAt: VRM1LookAt?
    public let expressions: VRM1Expressions?
}

public struct VRM1Meta: Sendable, Equatable, Codable {
    public let name: String
    public let version: String?
    public let authors: [String]
    public let copyrightInformation: String?
    public let contactInformation: String?
    public let references: [String]?
    public let thirdPartyLicenses: String?
    public let thumbnailImage: Int?
    public let licenseUrl: String
    public let avatarPermission: String?
    public let allowExcessivelyViolentUsage: Bool?
    public let allowExcessivelySexualUsage: Bool?
    public let commercialUsage: String?
    public let allowPoliticalOrReligiousUsage: Bool?
    public let allowAntisocialOrHateUsage: Bool?
    public let creditNotation: String?
    public let allowRedistribution: Bool?
    public let modification: String?
    public let otherLicenseUrl: String?
}

public struct VRM1Humanoid: Sendable, Equatable, Codable {
    public let humanBones: [String: VRM1HumanBone]
}

public struct VRM1HumanBone: Sendable, Equatable, Codable {
    public let node: Int
}

public struct VRM1FirstPerson: Sendable, Equatable, Codable {
    public let meshAnnotations: [VRM1MeshAnnotation]

    public init(meshAnnotations: [VRM1MeshAnnotation] = []) {
        self.meshAnnotations = meshAnnotations
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meshAnnotations = try c.decodeIfPresent([VRM1MeshAnnotation].self, forKey: .meshAnnotations) ?? []
    }
}

public struct VRM1MeshAnnotation: Sendable, Equatable, Codable {
    public let node: Int
    public let type: String
}

public struct VRM1LookAt: Sendable, Equatable, Codable {
    public let offsetFromHeadBone: [Float]?
    public let type: String?
    public let rangeMapHorizontalInner: VRM1LookAtRangeMap?
    public let rangeMapHorizontalOuter: VRM1LookAtRangeMap?
    public let rangeMapVerticalDown: VRM1LookAtRangeMap?
    public let rangeMapVerticalUp: VRM1LookAtRangeMap?
}

public struct VRM1LookAtRangeMap: Sendable, Equatable, Codable {
    public let inputMaxValue: Float?
    public let outputScale: Float?
}

public struct VRM1Expressions: Sendable, Equatable, Codable {
    public let preset: [String: VRM1Expression]?
    public let custom: [String: VRM1Expression]?
}

public struct VRM1Expression: Sendable, Equatable, Codable {
    public let morphTargetBinds: [VRM1MorphTargetBind]?
    public let materialColorBinds: [VRM1MaterialColorBind]?
    public let textureTransformBinds: [VRM1TextureTransformBind]?
    public let isBinary: Bool?
    public let overrideBlink: String?
    public let overrideLookAt: String?
    public let overrideMouth: String?
}

public struct VRM1MorphTargetBind: Sendable, Equatable, Codable {
    public let node: Int
    public let index: Int
    public let weight: Float
}

public struct VRM1MaterialColorBind: Sendable, Equatable, Codable {
    public let material: Int
    public let type: String
    public let targetValue: [Float]
}

public struct VRM1TextureTransformBind: Sendable, Equatable, Codable {
    public let material: Int
    public let scale: [Float]?
    public let offset: [Float]?
}

// MARK: - VRMC_springBone (1.0)

public struct VRM1SpringBoneExtension: Sendable, Equatable, Codable {
    public let specVersion: String
    public let colliders: [VRM1SpringBoneCollider]
    public let colliderGroups: [VRM1SpringBoneColliderGroup]
    public let springs: [VRM1SpringBoneSpring]

    public init(
        specVersion: String = "1.0",
        colliders: [VRM1SpringBoneCollider] = [],
        colliderGroups: [VRM1SpringBoneColliderGroup] = [],
        springs: [VRM1SpringBoneSpring] = []
    ) {
        self.specVersion = specVersion
        self.colliders = colliders
        self.colliderGroups = colliderGroups
        self.springs = springs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        specVersion = try c.decode(String.self, forKey: .specVersion)
        colliders = try c.decodeIfPresent([VRM1SpringBoneCollider].self, forKey: .colliders) ?? []
        colliderGroups = try c.decodeIfPresent([VRM1SpringBoneColliderGroup].self, forKey: .colliderGroups) ?? []
        springs = try c.decodeIfPresent([VRM1SpringBoneSpring].self, forKey: .springs) ?? []
    }
}

public struct VRM1SpringBoneCollider: Sendable, Equatable, Codable {
    public let node: Int
    public let shape: VRM1SpringBoneColliderShape
    public let extensions: [String: GLTFJSONValue]?
}

public struct VRM1SpringBoneExtendedColliderExtension: Sendable, Equatable, Codable {
    public let specVersion: String
    public let shape: VRM1SpringBoneExtendedColliderShape
}

public struct VRM1SpringBoneExtendedColliderShape: Sendable, Equatable, Codable {
    public let sphere: VRM1SpringBoneSphere?
    public let capsule: VRM1SpringBoneCapsule?
    public let plane: VRM1SpringBonePlane?
    public let sphereInside: VRM1SpringBoneSphere?
    public let capsuleInside: VRM1SpringBoneCapsule?
}

public struct VRM1SpringBonePlane: Sendable, Equatable, Codable {
    public let offset: [Float]?
    public let normal: [Float]?
}

public struct VRM1SpringBoneColliderShape: Sendable, Equatable, Codable {
    public let sphere: VRM1SpringBoneSphere?
    public let capsule: VRM1SpringBoneCapsule?
}

public struct VRM1SpringBoneSphere: Sendable, Equatable, Codable {
    public let offset: [Float]?
    public let radius: Float?
    public let inside: Bool?
}

public struct VRM1SpringBoneCapsule: Sendable, Equatable, Codable {
    public let offset: [Float]?
    public let radius: Float?
    public let tail: [Float]?
    public let inside: Bool?
}

public struct VRM1SpringBoneColliderGroup: Sendable, Equatable, Codable {
    public let name: String?
    public let colliders: [Int]

    public init(name: String? = nil, colliders: [Int] = []) {
        self.name = name
        self.colliders = colliders
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        colliders = try c.decodeIfPresent([Int].self, forKey: .colliders) ?? []
    }
}

public struct VRM1SpringBoneSpring: Sendable, Equatable, Codable {
    public let name: String?
    public let joints: [VRM1SpringBoneJoint]
    public let colliderGroups: [Int]
    public let center: Int?

    public init(
        name: String? = nil,
        joints: [VRM1SpringBoneJoint] = [],
        colliderGroups: [Int] = [],
        center: Int? = nil
    ) {
        self.name = name
        self.joints = joints
        self.colliderGroups = colliderGroups
        self.center = center
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        joints = try c.decodeIfPresent([VRM1SpringBoneJoint].self, forKey: .joints) ?? []
        colliderGroups = try c.decodeIfPresent([Int].self, forKey: .colliderGroups) ?? []
        center = try c.decodeIfPresent(Int.self, forKey: .center)
    }
}

public struct VRM1SpringBoneJoint: Sendable, Equatable, Codable {
    public let node: Int
    public let hitRadius: Float?
    public let stiffness: Float?
    public let gravityPower: Float?
    public let gravityDir: [Float]?
    public let dragForce: Float?
}

// MARK: - VRMC_materials_mtoon (1.0)

public struct VRM1MToonShadingShiftTextureInfo: Sendable, Equatable, Codable {
    public let index: Int
    public let texCoord: Int?
    public let scale: Float?
}

public struct VRM1MToonExtension: Sendable, Equatable, Codable {
    public let specVersion: String
    public let transparentWithZWrite: Bool?
    public let renderQueueOffsetNumber: Int?
    public let shadeColorFactor: [Float]?
    public let shadeMultiplyTexture: GLTFTextureInfo?
    public let shadingShiftFactor: Float?
    public let shadingShiftTexture: VRM1MToonShadingShiftTextureInfo?
    public let shadingToonyFactor: Float?
    public let giEqualizationFactor: Float?
    public let matcapFactor: [Float]?
    public let matcapTexture: GLTFTextureInfo?
    public let parametricRimColorFactor: [Float]?
    public let rimMultiplyTexture: GLTFTextureInfo?
    public let rimLightingMixFactor: Float?
    public let parametricRimFresnelPowerFactor: Float?
    public let parametricRimLiftFactor: Float?
    public let outlineWidthMode: String?
    public let outlineWidthFactor: Float?
    public let outlineWidthMultiplyTexture: GLTFTextureInfo?
    public let outlineColorFactor: [Float]?
    public let outlineLightingMixFactor: Float?
    public let uvAnimationMaskTexture: GLTFTextureInfo?
    public let uvAnimationScrollXSpeedFactor: Float?
    public let uvAnimationScrollYSpeedFactor: Float?
    public let uvAnimationRotationSpeedFactor: Float?
}

// MARK: - VRMC_node_constraint (1.0)

public struct VRM1NodeConstraintExtension: Sendable, Equatable, Codable {
    public let specVersion: String
    public let constraint: VRM1Constraint
}

public struct VRM1Constraint: Sendable, Equatable, Codable {
    public let roll: VRM1RollConstraint?
    public let aim: VRM1AimConstraint?
    public let rotation: VRM1RotationConstraint?
}

public struct VRM1RollConstraint: Sendable, Equatable, Codable {
    public let source: Int
    public let rollAxis: String
    public let weight: Float?
}

public struct VRM1AimConstraint: Sendable, Equatable, Codable {
    public let source: Int
    public let aimAxis: String
    public let weight: Float?
}

public struct VRM1RotationConstraint: Sendable, Equatable, Codable {
    public let source: Int
    public let weight: Float?
}
