import Foundation
import VRMGLTF

// MARK: - Errors & Version

public enum VRMError: Error, Equatable, Sendable {
    case missingVRMExtension
    case invalidGLB(GLBError)
    case invalidJSON(String)
    case missingRequiredHumanoidBones([VRMHumanoidBone])
    case cyclicNodeConstraint([Int])
    case unsupportedRequiredExtensions([String])
}

public enum VRMVersion: Sendable, Equatable, Hashable {
    case vrm0(specVersion: String)
    case vrm1(specVersion: String)

    public var isVRM0: Bool {
        if case .vrm0 = self { return true }
        return false
    }
}

// MARK: - Meta

public struct VRMMeta: Sendable, Equatable {
    public let name: String
    public let version: String?
    public let authors: [String]
    public let copyrightInformation: String?
    public let contactInformation: String?
    public let references: [String]
    public let thirdPartyLicenses: String?
    public let thumbnailImageIndex: Int?
    public let licenseURL: String?
    public let avatarPermission: String?
    public let allowExcessivelyViolentUsage: Bool
    public let allowExcessivelySexualUsage: Bool
    public let commercialUsage: String?
    public let allowPoliticalOrReligiousUsage: Bool
    public let allowAntisocialOrHateUsage: Bool
    public let creditNotation: String?
    public let allowRedistribution: Bool
    public let modification: String?
    public let otherLicenseUrl: String?

    public init(
        name: String,
        version: String? = nil,
        authors: [String] = [],
        copyrightInformation: String? = nil,
        contactInformation: String? = nil,
        references: [String] = [],
        thirdPartyLicenses: String? = nil,
        thumbnailImageIndex: Int? = nil,
        licenseURL: String? = nil,
        avatarPermission: String? = nil,
        allowExcessivelyViolentUsage: Bool = false,
        allowExcessivelySexualUsage: Bool = false,
        commercialUsage: String? = nil,
        allowPoliticalOrReligiousUsage: Bool = false,
        allowAntisocialOrHateUsage: Bool = false,
        creditNotation: String? = nil,
        allowRedistribution: Bool = false,
        modification: String? = nil,
        otherLicenseUrl: String? = nil
    ) {
        self.name = name
        self.version = version
        self.authors = authors
        self.copyrightInformation = copyrightInformation
        self.contactInformation = contactInformation
        self.references = references
        self.thirdPartyLicenses = thirdPartyLicenses
        self.thumbnailImageIndex = thumbnailImageIndex
        self.licenseURL = licenseURL
        self.avatarPermission = avatarPermission
        self.allowExcessivelyViolentUsage = allowExcessivelyViolentUsage
        self.allowExcessivelySexualUsage = allowExcessivelySexualUsage
        self.commercialUsage = commercialUsage
        self.allowPoliticalOrReligiousUsage = allowPoliticalOrReligiousUsage
        self.allowAntisocialOrHateUsage = allowAntisocialOrHateUsage
        self.creditNotation = creditNotation
        self.allowRedistribution = allowRedistribution
        self.modification = modification
        self.otherLicenseUrl = otherLicenseUrl
    }
}

// MARK: - Humanoid

public struct VRMHumanoid: Sendable, Equatable {
    public let humanBones: [VRMHumanoidBone: Int]

    public init(humanBones: [VRMHumanoidBone: Int]) {
        self.humanBones = humanBones
    }

    public func nodeIndex(for bone: VRMHumanoidBone) -> Int? {
        humanBones[bone]
    }

    public func missingRequiredBones() -> [VRMHumanoidBone] {
        VRMHumanoidBone.requiredBones.filter { humanBones[$0] == nil }.sorted { $0.rawValue < $1.rawValue }
    }
}

// MARK: - Expressions

public enum VRMExpressionPreset: String, CaseIterable, Sendable, Equatable, Hashable, Codable {
    // Emotions
    case happy, angry, sad, relaxed, surprised
    // Lip sync
    case aa, ih, ou, ee, oh
    // Blink
    case blink, blinkLeft, blinkRight
    // LookAt
    case lookUp, lookDown, lookLeft, lookRight
    // Neutral
    case neutral

    public var isBlink: Bool {
        self == .blink || self == .blinkLeft || self == .blinkRight
    }

    public var isLookAt: Bool {
        self == .lookUp || self == .lookDown || self == .lookLeft || self == .lookRight
    }

    public var isMouth: Bool {
        self == .aa || self == .ih || self == .ou || self == .ee || self == .oh
    }
}

public enum VRMExpressionKey: Sendable, Equatable, Hashable {
    case preset(VRMExpressionPreset)
    case custom(String)

    public var name: String {
        switch self {
        case .preset(let p): return p.rawValue
        case .custom(let s): return s
        }
    }
}

public enum VRMExpressionOverrideType: String, Sendable, Equatable, Codable {
    case none
    case block
    case blend
}

public struct VRMMorphTargetBind: Sendable, Equatable {
    public let node: Int
    public let index: Int
    public let weight: Float

    public init(node: Int, index: Int, weight: Float) {
        self.node = node
        self.index = index
        self.weight = weight
    }
}

public enum VRMMaterialColorType: String, Sendable, Equatable, Codable {
    case color
    case emissionColor
    case shadeColor
    case matcapColor
    case rimColor
    case outlineColor
}

public struct VRMMaterialColorBind: Sendable, Equatable {
    public let material: Int
    public let type: VRMMaterialColorType
    public let targetValue: SIMD4<Float>

    public init(material: Int, type: VRMMaterialColorType, targetValue: SIMD4<Float>) {
        self.material = material
        self.type = type
        self.targetValue = targetValue
    }
}

public struct VRMTextureTransformBind: Sendable, Equatable {
    public let material: Int
    public let scale: SIMD2<Float>
    public let offset: SIMD2<Float>

    public init(material: Int, scale: SIMD2<Float>, offset: SIMD2<Float>) {
        self.material = material
        self.scale = scale
        self.offset = offset
    }
}

public struct VRMExpression: Sendable, Equatable {
    public let morphTargetBinds: [VRMMorphTargetBind]
    public let materialColorBinds: [VRMMaterialColorBind]
    public let textureTransformBinds: [VRMTextureTransformBind]
    public let isBinary: Bool
    public let overrideBlink: VRMExpressionOverrideType
    public let overrideLookAt: VRMExpressionOverrideType
    public let overrideMouth: VRMExpressionOverrideType

    public init(
        morphTargetBinds: [VRMMorphTargetBind] = [],
        materialColorBinds: [VRMMaterialColorBind] = [],
        textureTransformBinds: [VRMTextureTransformBind] = [],
        isBinary: Bool = false,
        overrideBlink: VRMExpressionOverrideType = .none,
        overrideLookAt: VRMExpressionOverrideType = .none,
        overrideMouth: VRMExpressionOverrideType = .none
    ) {
        self.morphTargetBinds = morphTargetBinds
        self.materialColorBinds = materialColorBinds
        self.textureTransformBinds = textureTransformBinds
        self.isBinary = isBinary
        self.overrideBlink = overrideBlink
        self.overrideLookAt = overrideLookAt
        self.overrideMouth = overrideMouth
    }
}

// MARK: - LookAt & FirstPerson

public enum VRMLookAtType: String, Sendable, Equatable, Codable {
    case bone
    case expression
}

public struct VRMCurveKeyframe: Sendable, Equatable {
    public let time: Float
    public let value: Float
    public let inTangent: Float
    public let outTangent: Float

    public init(time: Float, value: Float, inTangent: Float = 0, outTangent: Float = 0) {
        self.time = time
        self.value = value
        self.inTangent = inTangent
        self.outTangent = outTangent
    }
}

public struct VRMLookAtRangeMap: Sendable, Equatable {
    public let inputMaxValue: Float
    public let outputScale: Float
    /// Optional VRM 0.x non-linear Hermite curve keyframes (`time` in `[0, 1]`, `value` in `[0, 1]`).
    public let curveKeyframes: [VRMCurveKeyframe]?

    public init(
        inputMaxValue: Float = 90.0,
        outputScale: Float = 10.0,
        curveKeyframes: [VRMCurveKeyframe]? = nil
    ) {
        self.inputMaxValue = inputMaxValue
        self.outputScale = outputScale
        self.curveKeyframes = curveKeyframes
    }

    /// Maps an input angle (in degrees, `>= 0`) into the output range (degrees for bone, weight for expression).
    public func evaluate(degrees: Float) -> Float {
        let maxIn = max(inputMaxValue, 1e-4)
        let t = min(max(degrees, 0), maxIn) / maxIn
        guard let keys = curveKeyframes, keys.count >= 2 else {
            return t * outputScale
        }
        if t <= keys[0].time { return keys[0].value * outputScale }
        if t >= keys[keys.count - 1].time { return keys[keys.count - 1].value * outputScale }
        for i in 0..<(keys.count - 1) {
            let k0 = keys[i]
            let k1 = keys[i + 1]
            if t >= k0.time && t <= k1.time {
                let dt = max(k1.time - k0.time, 1e-5)
                let u = (t - k0.time) / dt
                let u2 = u * u
                let u3 = u2 * u
                let h00 = 2 * u3 - 3 * u2 + 1
                let h10 = u3 - 2 * u2 + u
                let h01 = -2 * u3 + 3 * u2
                let h11 = u3 - u2
                let val = h00 * k0.value + h10 * dt * k0.outTangent + h01 * k1.value + h11 * dt * k1.inTangent
                return val * outputScale
            }
        }
        return t * outputScale
    }
}

public struct VRMLookAt: Sendable, Equatable {
    public let offsetFromHeadBone: SIMD3<Float>
    public let type: VRMLookAtType
    public let rangeMapHorizontalInner: VRMLookAtRangeMap
    public let rangeMapHorizontalOuter: VRMLookAtRangeMap
    public let rangeMapVerticalDown: VRMLookAtRangeMap
    public let rangeMapVerticalUp: VRMLookAtRangeMap

    public static let `default` = VRMLookAt()

    public init(
        offsetFromHeadBone: SIMD3<Float> = SIMD3<Float>(0, 0.06, 0),
        type: VRMLookAtType = .bone,
        rangeMapHorizontalInner: VRMLookAtRangeMap = VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 10),
        rangeMapHorizontalOuter: VRMLookAtRangeMap = VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 10),
        rangeMapVerticalDown: VRMLookAtRangeMap = VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 10),
        rangeMapVerticalUp: VRMLookAtRangeMap = VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 10)
    ) {
        self.offsetFromHeadBone = offsetFromHeadBone
        self.type = type
        self.rangeMapHorizontalInner = rangeMapHorizontalInner
        self.rangeMapHorizontalOuter = rangeMapHorizontalOuter
        self.rangeMapVerticalDown = rangeMapVerticalDown
        self.rangeMapVerticalUp = rangeMapVerticalUp
    }
}

public enum VRMFirstPersonType: String, Sendable, Equatable, Codable {
    case auto
    case both
    case thirdPersonOnly
    case firstPersonOnly
}

public struct VRMFirstPersonAnnotation: Sendable, Equatable {
    public let node: Int
    public let type: VRMFirstPersonType

    public init(node: Int, type: VRMFirstPersonType) {
        self.node = node
        self.type = type
    }
}

public struct VRMFirstPerson: Sendable, Equatable {
    public let meshAnnotations: [VRMFirstPersonAnnotation]

    public static let empty = VRMFirstPerson(meshAnnotations: [])

    public init(meshAnnotations: [VRMFirstPersonAnnotation]) {
        self.meshAnnotations = meshAnnotations
    }
}

// MARK: - SpringBone

public enum VRMSpringBoneColliderShape: Sendable, Equatable {
    case sphere(offset: SIMD3<Float>, radius: Float)
    case capsule(offset: SIMD3<Float>, radius: Float, tail: SIMD3<Float>)
    case plane(offset: SIMD3<Float>, normal: SIMD3<Float>)
    case sphereInside(offset: SIMD3<Float>, radius: Float)
    case capsuleInside(offset: SIMD3<Float>, radius: Float, tail: SIMD3<Float>)
}

/// World-space dynamic collider attached at runtime (e.g., VR hands or scene geometry).
public struct VRMExternalSpringBoneCollider: Sendable, Equatable, Identifiable {
    public let id: String
    public var shape: VRMSpringBoneColliderShape
    /// Optional set of spring names this collider applies to (`nil` = no name restriction).
    public var targetSpringNames: Set<String>?
    /// Optional set of spring indices this collider applies to (`nil` = no index restriction).
    public var targetSpringIndices: Set<Int>?

    public init(
        id: String,
        shape: VRMSpringBoneColliderShape,
        targetSpringNames: Set<String>? = nil,
        targetSpringIndices: Set<Int>? = nil
    ) {
        self.id = id
        self.shape = shape
        self.targetSpringNames = targetSpringNames
        self.targetSpringIndices = targetSpringIndices
    }

    /// Returns `true` when this external collider should affect the given spring chain.
    public func applies(toSpringIndex index: Int, name: String?) -> Bool {
        if targetSpringNames == nil && targetSpringIndices == nil {
            return true
        }
        if let indices = targetSpringIndices, indices.contains(index) {
            return true
        }
        if let names = targetSpringNames, let name, names.contains(name) {
            return true
        }
        return false
    }
}

public struct VRMSpringBoneCollider: Sendable, Equatable {
    public let node: Int
    public let shape: VRMSpringBoneColliderShape

    public init(node: Int, shape: VRMSpringBoneColliderShape) {
        self.node = node
        self.shape = shape
    }
}

public struct VRMSpringBoneColliderGroup: Sendable, Equatable {
    public let name: String?
    public let colliders: [Int]

    public init(name: String? = nil, colliders: [Int]) {
        self.name = name
        self.colliders = colliders
    }
}

public struct VRMSpringBoneJoint: Sendable, Equatable {
    public let node: Int
    public let hitRadius: Float
    public let stiffness: Float
    public let gravityPower: Float
    public let gravityDir: SIMD3<Float>
    public let dragForce: Float

    public init(
        node: Int,
        hitRadius: Float = 0.0,
        stiffness: Float = 1.0,
        gravityPower: Float = 0.0,
        gravityDir: SIMD3<Float> = SIMD3<Float>(0, -1, 0),
        dragForce: Float = 0.5
    ) {
        self.node = node
        self.hitRadius = hitRadius
        self.stiffness = stiffness
        self.gravityPower = gravityPower
        self.gravityDir = gravityDir
        self.dragForce = dragForce
    }
}

public struct VRMSpringBoneSpring: Sendable, Equatable {
    public let name: String?
    public let joints: [VRMSpringBoneJoint]
    public let colliderGroups: [Int]
    public let center: Int?
    /// When `true` (migrated VRM 0.x chains), the final leaf joint is simulated with a 7cm virtual tail per UniVRM.
    public let hasVirtualTail: Bool

    public init(
        name: String? = nil,
        joints: [VRMSpringBoneJoint],
        colliderGroups: [Int] = [],
        center: Int? = nil,
        hasVirtualTail: Bool = false
    ) {
        self.name = name
        self.joints = joints
        self.colliderGroups = colliderGroups
        self.center = center
        self.hasVirtualTail = hasVirtualTail
    }
}

public struct VRMSpringBone: Sendable, Equatable {
    public let colliders: [VRMSpringBoneCollider]
    public let colliderGroups: [VRMSpringBoneColliderGroup]
    public let springs: [VRMSpringBoneSpring]

    public static let empty = VRMSpringBone(colliders: [], colliderGroups: [], springs: [])

    public init(
        colliders: [VRMSpringBoneCollider],
        colliderGroups: [VRMSpringBoneColliderGroup],
        springs: [VRMSpringBoneSpring]
    ) {
        self.colliders = colliders
        self.colliderGroups = colliderGroups
        self.springs = springs
    }
}

// MARK: - Materials (MToon 1.0 & Standard/Unlit)

public enum VRMMToonOutlineWidthMode: String, Sendable, Equatable, Codable {
    case none
    case worldCoordinates
    case screenCoordinates
}

public struct VRMMToonMaterial: Sendable, Equatable {
    public let name: String?
    public let alphaMode: GLTFAlphaMode
    public let alphaCutoff: Float
    public let doubleSided: Bool
    public let transparentWithZWrite: Bool
    public let renderQueueOffsetNumber: Int

    // Lit & Shade
    public let baseColorFactor: SIMD4<Float>
    public let baseColorTextureIndex: Int?
    public let shadeColorFactor: SIMD3<Float>
    public let shadeMultiplyTextureIndex: Int?
    public let shadingShiftFactor: Float
    public let shadingShiftTextureIndex: Int?
    public let shadingShiftTextureScale: Float
    public let shadingToonyFactor: Float
    public let giEqualizationFactor: Float

    // Normal & Emissive
    public let normalTextureIndex: Int?
    public let normalTextureScale: Float
    public let emissiveFactor: SIMD3<Float>
    public let emissiveTextureIndex: Int?
    public let emissiveStrength: Float

    // MatCap & Rim
    public let matcapFactor: SIMD3<Float>
    public let matcapTextureIndex: Int?
    public let parametricRimColorFactor: SIMD3<Float>
    public let rimMultiplyTextureIndex: Int?
    public let rimLightingMixFactor: Float
    public let parametricRimFresnelPowerFactor: Float
    public let parametricRimLiftFactor: Float

    // Outline
    public let outlineWidthMode: VRMMToonOutlineWidthMode
    public let outlineWidthFactor: Float
    public let outlineWidthMultiplyTextureIndex: Int?
    public let outlineColorFactor: SIMD3<Float>
    public let outlineLightingMixFactor: Float

    // UV Animation
    public let uvAnimationMaskTextureIndex: Int?
    public let uvAnimationScrollXSpeedFactor: Float
    public let uvAnimationScrollYSpeedFactor: Float
    public let uvAnimationRotationSpeedFactor: Float

    // Base UV transform
    public let textureScale: SIMD2<Float>
    public let textureOffset: SIMD2<Float>
    public let textureRotation: Float

    public init(
        name: String? = nil,
        alphaMode: GLTFAlphaMode = .opaque,
        alphaCutoff: Float = 0.5,
        doubleSided: Bool = false,
        transparentWithZWrite: Bool = false,
        renderQueueOffsetNumber: Int = 0,
        baseColorFactor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1),
        baseColorTextureIndex: Int? = nil,
        shadeColorFactor: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        shadeMultiplyTextureIndex: Int? = nil,
        shadingShiftFactor: Float = 0.0,
        shadingShiftTextureIndex: Int? = nil,
        shadingShiftTextureScale: Float = 1.0,
        shadingToonyFactor: Float = 0.9,
        giEqualizationFactor: Float = 0.9,
        normalTextureIndex: Int? = nil,
        normalTextureScale: Float = 1.0,
        emissiveFactor: SIMD3<Float> = .zero,
        emissiveTextureIndex: Int? = nil,
        emissiveStrength: Float = 1.0,
        matcapFactor: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        matcapTextureIndex: Int? = nil,
        parametricRimColorFactor: SIMD3<Float> = .zero,
        rimMultiplyTextureIndex: Int? = nil,
        rimLightingMixFactor: Float = 1.0,
        parametricRimFresnelPowerFactor: Float = 5.0,
        parametricRimLiftFactor: Float = 0.0,
        outlineWidthMode: VRMMToonOutlineWidthMode = .none,
        outlineWidthFactor: Float = 0.0,
        outlineWidthMultiplyTextureIndex: Int? = nil,
        outlineColorFactor: SIMD3<Float> = .zero,
        outlineLightingMixFactor: Float = 1.0,
        uvAnimationMaskTextureIndex: Int? = nil,
        uvAnimationScrollXSpeedFactor: Float = 0.0,
        uvAnimationScrollYSpeedFactor: Float = 0.0,
        uvAnimationRotationSpeedFactor: Float = 0.0,
        textureScale: SIMD2<Float> = SIMD2<Float>(1, 1),
        textureOffset: SIMD2<Float> = .zero,
        textureRotation: Float = 0.0
    ) {
        self.name = name
        self.alphaMode = alphaMode
        self.alphaCutoff = alphaCutoff
        self.doubleSided = doubleSided
        self.transparentWithZWrite = transparentWithZWrite
        self.renderQueueOffsetNumber = renderQueueOffsetNumber
        self.baseColorFactor = baseColorFactor
        self.baseColorTextureIndex = baseColorTextureIndex
        self.shadeColorFactor = shadeColorFactor
        self.shadeMultiplyTextureIndex = shadeMultiplyTextureIndex
        self.shadingShiftFactor = shadingShiftFactor
        self.shadingShiftTextureIndex = shadingShiftTextureIndex
        self.shadingShiftTextureScale = shadingShiftTextureScale
        self.shadingToonyFactor = shadingToonyFactor
        self.giEqualizationFactor = giEqualizationFactor
        self.normalTextureIndex = normalTextureIndex
        self.normalTextureScale = normalTextureScale
        self.emissiveFactor = emissiveFactor
        self.emissiveTextureIndex = emissiveTextureIndex
        self.emissiveStrength = emissiveStrength
        self.matcapFactor = matcapFactor
        self.matcapTextureIndex = matcapTextureIndex
        self.parametricRimColorFactor = parametricRimColorFactor
        self.rimMultiplyTextureIndex = rimMultiplyTextureIndex
        self.rimLightingMixFactor = rimLightingMixFactor
        self.parametricRimFresnelPowerFactor = parametricRimFresnelPowerFactor
        self.parametricRimLiftFactor = parametricRimLiftFactor
        self.outlineWidthMode = outlineWidthMode
        self.outlineWidthFactor = outlineWidthFactor
        self.outlineWidthMultiplyTextureIndex = outlineWidthMultiplyTextureIndex
        self.outlineColorFactor = outlineColorFactor
        self.outlineLightingMixFactor = outlineLightingMixFactor
        self.uvAnimationMaskTextureIndex = uvAnimationMaskTextureIndex
        self.uvAnimationScrollXSpeedFactor = uvAnimationScrollXSpeedFactor
        self.uvAnimationScrollYSpeedFactor = uvAnimationScrollYSpeedFactor
        self.uvAnimationRotationSpeedFactor = uvAnimationRotationSpeedFactor
        self.textureScale = textureScale
        self.textureOffset = textureOffset
        self.textureRotation = textureRotation
    }
}

public struct VRMStandardMaterial: Sendable, Equatable {
    public let name: String?
    public let alphaMode: GLTFAlphaMode
    public let alphaCutoff: Float
    public let doubleSided: Bool
    public let baseColorFactor: SIMD4<Float>
    public let baseColorTextureIndex: Int?
    public let metallicFactor: Float
    public let roughnessFactor: Float
    public let metallicRoughnessTextureIndex: Int?
    public let normalTextureIndex: Int?
    public let normalTextureScale: Float
    public let occlusionTextureIndex: Int?
    public let occlusionStrength: Float
    public let emissiveFactor: SIMD3<Float>
    public let emissiveTextureIndex: Int?
    public let emissiveStrength: Float
    public let isUnlit: Bool
    public let transparentWithZWrite: Bool
    public let textureScale: SIMD2<Float>
    public let textureOffset: SIMD2<Float>
    public let textureRotation: Float

    public init(
        name: String? = nil,
        alphaMode: GLTFAlphaMode = .opaque,
        alphaCutoff: Float = 0.5,
        doubleSided: Bool = false,
        baseColorFactor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1),
        baseColorTextureIndex: Int? = nil,
        metallicFactor: Float = 1.0,
        roughnessFactor: Float = 1.0,
        metallicRoughnessTextureIndex: Int? = nil,
        normalTextureIndex: Int? = nil,
        normalTextureScale: Float = 1.0,
        occlusionTextureIndex: Int? = nil,
        occlusionStrength: Float = 1.0,
        emissiveFactor: SIMD3<Float> = .zero,
        emissiveTextureIndex: Int? = nil,
        emissiveStrength: Float = 1.0,
        isUnlit: Bool = false,
        transparentWithZWrite: Bool = false,
        textureScale: SIMD2<Float> = SIMD2<Float>(1, 1),
        textureOffset: SIMD2<Float> = .zero,
        textureRotation: Float = 0.0
    ) {
        self.name = name
        self.alphaMode = alphaMode
        self.alphaCutoff = alphaCutoff
        self.doubleSided = doubleSided
        self.baseColorFactor = baseColorFactor
        self.baseColorTextureIndex = baseColorTextureIndex
        self.metallicFactor = metallicFactor
        self.roughnessFactor = roughnessFactor
        self.metallicRoughnessTextureIndex = metallicRoughnessTextureIndex
        self.normalTextureIndex = normalTextureIndex
        self.normalTextureScale = normalTextureScale
        self.occlusionTextureIndex = occlusionTextureIndex
        self.occlusionStrength = occlusionStrength
        self.emissiveFactor = emissiveFactor
        self.emissiveTextureIndex = emissiveTextureIndex
        self.emissiveStrength = emissiveStrength
        self.isUnlit = isUnlit
        self.transparentWithZWrite = transparentWithZWrite
        self.textureScale = textureScale
        self.textureOffset = textureOffset
        self.textureRotation = textureRotation
    }
}

public enum VRMMaterial: Sendable, Equatable {
    case mtoon(VRMMToonMaterial)
    case pbr(VRMStandardMaterial)
    case unlit(VRMStandardMaterial)

    public var name: String? {
        switch self {
        case .mtoon(let m): return m.name
        case .pbr(let m), .unlit(let m): return m.name
        }
    }
}

// MARK: - Node Constraints (VRMC_node_constraint)

public enum VRMRollAxis: String, Sendable, Equatable, Codable {
    case x = "X"
    case y = "Y"
    case z = "Z"

    public var vector: SIMD3<Float> {
        switch self {
        case .x: return SIMD3<Float>(1, 0, 0)
        case .y: return SIMD3<Float>(0, 1, 0)
        case .z: return SIMD3<Float>(0, 0, 1)
        }
    }
}

public enum VRMAimAxis: String, Sendable, Equatable, Codable {
    case positiveX = "PositiveX"
    case negativeX = "NegativeX"
    case positiveY = "PositiveY"
    case negativeY = "NegativeY"
    case positiveZ = "PositiveZ"
    case negativeZ = "NegativeZ"

    public var vector: SIMD3<Float> {
        switch self {
        case .positiveX: return SIMD3<Float>(1, 0, 0)
        case .negativeX: return SIMD3<Float>(-1, 0, 0)
        case .positiveY: return SIMD3<Float>(0, 1, 0)
        case .negativeY: return SIMD3<Float>(0, -1, 0)
        case .positiveZ: return SIMD3<Float>(0, 0, 1)
        case .negativeZ: return SIMD3<Float>(0, 0, -1)
        }
    }
}

public enum VRMNodeConstraintKind: Sendable, Equatable {
    case roll(source: Int, axis: VRMRollAxis, weight: Float)
    case aim(source: Int, axis: VRMAimAxis, weight: Float)
    case rotation(source: Int, weight: Float)

    public var sourceNode: Int {
        switch self {
        case .roll(let s, _, _), .aim(let s, _, _), .rotation(let s, _):
            return s
        }
    }
}

public struct VRMNodeConstraint: Sendable, Equatable {
    public let destinationNode: Int
    public let kind: VRMNodeConstraintKind

    public init(destinationNode: Int, kind: VRMNodeConstraintKind) {
        self.destinationNode = destinationNode
        self.kind = kind
    }
}

// MARK: - Unified VRMDocument

/// Unified, version-normalized representation of a loaded VRM 0.x or VRM 1.0 asset.
/// All VRM 0.x assets are migrated to VRM 1.0 semantics on load.
public struct VRMDocument: Sendable {
    public let version: VRMVersion
    public let gltf: GLTFDocument
    public let binaryChunk: Data?
    /// `true` when loaded from VRM 0.x so geometry/node builders apply the 180-degree Y rotation.
    public let requiresVRM0CoordinateConversion: Bool
    public let meta: VRMMeta
    public let humanoid: VRMHumanoid
    public let expressions: [VRMExpressionKey: VRMExpression]
    public let lookAt: VRMLookAt
    public let firstPerson: VRMFirstPerson
    public let springBone: VRMSpringBone
    public let materials: [VRMMaterial]
    public let nodeConstraints: [VRMNodeConstraint]

    public var bufferReader: GLTFBufferReader {
        GLTFBufferReader(document: gltf, binaryChunk: binaryChunk)
    }

    public init(
        version: VRMVersion,
        gltf: GLTFDocument,
        binaryChunk: Data?,
        requiresVRM0CoordinateConversion: Bool,
        meta: VRMMeta,
        humanoid: VRMHumanoid,
        expressions: [VRMExpressionKey: VRMExpression],
        lookAt: VRMLookAt,
        firstPerson: VRMFirstPerson,
        springBone: VRMSpringBone,
        materials: [VRMMaterial],
        nodeConstraints: [VRMNodeConstraint]
    ) {
        self.version = version
        self.gltf = gltf
        self.binaryChunk = binaryChunk
        self.requiresVRM0CoordinateConversion = requiresVRM0CoordinateConversion
        self.meta = meta
        self.humanoid = humanoid
        self.expressions = expressions
        self.lookAt = lookAt
        self.firstPerson = firstPerson
        self.springBone = springBone
        self.materials = materials
        self.nodeConstraints = nodeConstraints
    }
}

// MARK: - Thumbnail & Metadata Preview

/// Lightweight metadata and thumbnail payload extracted from a `.vrm` file without
/// building the full `VRMDocument` or loading mesh/texture hierarchies.
public struct VRMMetadataPreview: Sendable, Equatable {
    public let version: VRMVersion
    public let meta: VRMMeta
    public let thumbnailImageData: Data?
    public let thumbnailMimeType: String?

    public init(
        version: VRMVersion,
        meta: VRMMeta,
        thumbnailImageData: Data? = nil,
        thumbnailMimeType: String? = nil
    ) {
        self.version = version
        self.meta = meta
        self.thumbnailImageData = thumbnailImageData
        self.thumbnailMimeType = thumbnailMimeType
    }
}

public extension VRMDocument {
    /// Reads the raw encoded bytes (PNG/JPEG/WebP) of the avatar's thumbnail image, if present.
    func readThumbnailImageData() -> Data? {
        readThumbnailImage()?.data
    }

    /// Reads the raw encoded bytes and MIME type of the avatar's thumbnail image, if present.
    func readThumbnailImage() -> (data: Data, mimeType: String?)? {
        guard let imageIndex = meta.thumbnailImageIndex else { return nil }
        return try? bufferReader.readImageData(imageIndex: imageIndex)
    }
}
