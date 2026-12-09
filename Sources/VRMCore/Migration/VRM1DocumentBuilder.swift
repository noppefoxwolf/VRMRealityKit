import Foundation
import VRMGLTF

/// Constructs a unified `VRMDocument` from a VRM 1.0 (`VRMC_vrm`) extension and glTF container.
enum VRM1DocumentBuilder {

    static func build(
        vrm1: VRM1Extension,
        gltf: GLTFDocument,
        binaryChunk: Data?
    ) throws -> VRMDocument {
        let meta = VRMLoaderCore.makeVRM1Meta(vrm1)

        var boneMap: [VRMHumanoidBone: Int] = [:]
        for (name, bone) in vrm1.humanoid.humanBones {
            if let mapped = VRMHumanoidBone(vrm1Name: name) {
                boneMap[mapped] = bone.node
            }
        }
        let humanoid = VRMHumanoid(humanBones: boneMap)

        var expressions: [VRMExpressionKey: VRMExpression] = [:]
        if let presets = vrm1.expressions?.preset {
            for (name, expr) in presets {
                if let preset = VRMExpressionPreset(rawValue: name) {
                    expressions[.preset(preset)] = convertVRM1Expression(expr)
                } else {
                    expressions[.custom(name)] = convertVRM1Expression(expr)
                }
            }
        }
        if let customs = vrm1.expressions?.custom {
            for (name, expr) in customs {
                expressions[.custom(name)] = convertVRM1Expression(expr)
            }
        }

        let lookAt = convertVRM1LookAt(vrm1.lookAt)
        let firstPerson = VRMFirstPerson(
            meshAnnotations: (vrm1.firstPerson?.meshAnnotations ?? []).map {
                VRMFirstPersonAnnotation(
                    node: $0.node,
                    type: VRMFirstPersonType(rawValue: $0.type) ?? .auto
                )
            }
        )

        let springBone: VRMSpringBone
        if let sbRaw = gltf.extensions?["VRMC_springBone"] {
            let sb1 = try sbRaw.decode(VRM1SpringBoneExtension.self)
            springBone = convertVRM1SpringBone(sb1)
        } else {
            springBone = .empty
        }

        let materials = gltf.materials.map { convertVRM1Material($0) }
        let nodeConstraints = extractNodeConstraints(from: gltf)

        return VRMDocument(
            version: .vrm1(specVersion: vrm1.specVersion),
            gltf: gltf,
            binaryChunk: binaryChunk,
            requiresVRM0CoordinateConversion: false,
            meta: meta,
            humanoid: humanoid,
            expressions: expressions,
            lookAt: lookAt,
            firstPerson: firstPerson,
            springBone: springBone,
            materials: materials,
            nodeConstraints: nodeConstraints
        )
    }

    private static func convertVRM1Expression(_ e: VRM1Expression) -> VRMExpression {
        VRMExpression(
            morphTargetBinds: (e.morphTargetBinds ?? []).map {
                VRMMorphTargetBind(node: $0.node, index: $0.index, weight: $0.weight)
            },
            materialColorBinds: (e.materialColorBinds ?? []).compactMap { bind in
                guard let type = VRMMaterialColorType(rawValue: bind.type) else { return nil }
                return VRMMaterialColorBind(material: bind.material, type: type, targetValue: VRMLoaderCore.vec4(bind.targetValue, default: SIMD4<Float>(1, 1, 1, 1)))
            },
            textureTransformBinds: (e.textureTransformBinds ?? []).map { bind in
                VRMTextureTransformBind(
                    material: bind.material,
                    scale: VRMLoaderCore.vec2(bind.scale, default: SIMD2<Float>(1, 1)),
                    offset: VRMLoaderCore.vec2(bind.offset, default: .zero)
                )
            },
            isBinary: e.isBinary ?? false,
            overrideBlink: VRMExpressionOverrideType(rawValue: e.overrideBlink ?? "none") ?? .none,
            overrideLookAt: VRMExpressionOverrideType(rawValue: e.overrideLookAt ?? "none") ?? .none,
            overrideMouth: VRMExpressionOverrideType(rawValue: e.overrideMouth ?? "none") ?? .none
        )
    }

    private static func convertVRM1LookAt(_ l: VRM1LookAt?) -> VRMLookAt {
        guard let l else { return .default }
        return VRMLookAt(
            offsetFromHeadBone: VRMLoaderCore.vec3(l.offsetFromHeadBone, default: SIMD3<Float>(0, 0.06, 0)),
            type: VRMLookAtType(rawValue: l.type ?? "bone") ?? .bone,
            rangeMapHorizontalInner: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapHorizontalInner?.inputMaxValue ?? 90,
                outputScale: l.rangeMapHorizontalInner?.outputScale ?? 10
            ),
            rangeMapHorizontalOuter: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapHorizontalOuter?.inputMaxValue ?? 90,
                outputScale: l.rangeMapHorizontalOuter?.outputScale ?? 10
            ),
            rangeMapVerticalDown: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapVerticalDown?.inputMaxValue ?? 90,
                outputScale: l.rangeMapVerticalDown?.outputScale ?? 10
            ),
            rangeMapVerticalUp: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapVerticalUp?.inputMaxValue ?? 90,
                outputScale: l.rangeMapVerticalUp?.outputScale ?? 10
            )
        )
    }

    private static func convertVRM1SpringBone(_ sb: VRM1SpringBoneExtension) -> VRMSpringBone {
        var colliders: [VRMSpringBoneCollider] = []
        var indexRemap: [Int: Int] = [:]
        colliders.reserveCapacity(sb.colliders.count)

        for (rawIdx, c) in sb.colliders.enumerated() {
            var converted: VRMSpringBoneCollider?
            if let extRaw = c.extensions?["VRMC_springBone_extended_collider"],
               let ext = try? extRaw.decode(VRM1SpringBoneExtendedColliderExtension.self) {
                if let plane = ext.shape.plane {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .plane(
                            offset: VRMLoaderCore.vec3(plane.offset, default: .zero),
                            normal: vrmNormalize(VRMLoaderCore.vec3(plane.normal, default: SIMD3<Float>(0, 1, 0)))
                        )
                    )
                } else if let extSphere = ext.shape.sphere {
                    let offset = VRMLoaderCore.vec3(extSphere.offset, default: .zero)
                    let radius = extSphere.radius ?? 0
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: (extSphere.inside == true)
                            ? .sphereInside(offset: offset, radius: radius)
                            : .sphere(offset: offset, radius: radius)
                    )
                } else if let extCapsule = ext.shape.capsule {
                    let offset = VRMLoaderCore.vec3(extCapsule.offset, default: .zero)
                    let radius = extCapsule.radius ?? 0
                    let tail = VRMLoaderCore.vec3(extCapsule.tail, default: .zero)
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: (extCapsule.inside == true)
                            ? .capsuleInside(offset: offset, radius: radius, tail: tail)
                            : .capsule(offset: offset, radius: radius, tail: tail)
                    )
                } else if let si = ext.shape.sphereInside {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .sphereInside(offset: VRMLoaderCore.vec3(si.offset, default: .zero), radius: si.radius ?? 0)
                    )
                } else if let ci = ext.shape.capsuleInside {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .capsuleInside(
                            offset: VRMLoaderCore.vec3(ci.offset, default: .zero),
                            radius: ci.radius ?? 0,
                            tail: VRMLoaderCore.vec3(ci.tail, default: .zero)
                        )
                    )
                }
            }
            if converted == nil {
                if let sphere = c.shape.sphere {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .sphere(offset: VRMLoaderCore.vec3(sphere.offset, default: .zero), radius: sphere.radius ?? 0)
                    )
                } else if let capsule = c.shape.capsule {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .capsule(
                            offset: VRMLoaderCore.vec3(capsule.offset, default: .zero),
                            radius: capsule.radius ?? 0,
                            tail: VRMLoaderCore.vec3(capsule.tail, default: .zero)
                        )
                    )
                }
            }
            if let converted {
                indexRemap[rawIdx] = colliders.count
                colliders.append(converted)
            }
        }

        let groups = sb.colliderGroups.map { group in
            VRMSpringBoneColliderGroup(
                name: group.name,
                colliders: group.colliders.compactMap { indexRemap[$0] }
            )
        }

        let springs = sb.springs.map { s in
            VRMSpringBoneSpring(
                name: s.name,
                joints: s.joints.map { j in
                    VRMSpringBoneJoint(
                        node: j.node,
                        hitRadius: j.hitRadius ?? 0,
                        stiffness: j.stiffness ?? 1.0,
                        gravityPower: j.gravityPower ?? 0,
                        gravityDir: VRMLoaderCore.vec3(j.gravityDir, default: SIMD3<Float>(0, -1, 0)),
                        dragForce: j.dragForce ?? 0.5
                    )
                },
                colliderGroups: s.colliderGroups,
                center: s.center
            )
        }

        return VRMSpringBone(colliders: colliders, colliderGroups: groups, springs: springs)
    }

    static func convertVRM1Material(_ mat: GLTFMaterial) -> VRMMaterial {
        let pbr = mat.pbrMetallicRoughness
        let baseColor = VRMLoaderCore.vec4(pbr?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
        let emissive = VRMLoaderCore.vec3(mat.emissiveFactor, default: .zero)

        if let mtoonRaw = mat.extensions?["VRMC_materials_mtoon"],
           let m = try? mtoonRaw.decode(VRM1MToonExtension.self) {
            let transform = pbr?.baseColorTexture?.textureTransform
            return .mtoon(VRMMToonMaterial(
                name: mat.name,
                alphaMode: mat.alphaMode,
                alphaCutoff: mat.alphaCutoff,
                doubleSided: mat.doubleSided,
                transparentWithZWrite: m.transparentWithZWrite ?? false,
                renderQueueOffsetNumber: m.renderQueueOffsetNumber ?? 0,
                baseColorFactor: baseColor,
                baseColorTextureIndex: pbr?.baseColorTexture?.index,
                shadeColorFactor: VRMLoaderCore.vec3(m.shadeColorFactor, default: SIMD3<Float>(1, 1, 1)),
                shadeMultiplyTextureIndex: m.shadeMultiplyTexture?.index,
                shadingShiftFactor: m.shadingShiftFactor ?? 0,
                shadingShiftTextureIndex: m.shadingShiftTexture?.index,
                shadingShiftTextureScale: m.shadingShiftTexture?.scale ?? 1.0,
                shadingToonyFactor: m.shadingToonyFactor ?? 0.9,
                giEqualizationFactor: m.giEqualizationFactor ?? 0.9,
                normalTextureIndex: mat.normalTexture?.index,
                normalTextureScale: mat.normalTexture?.scale ?? 1.0,
                emissiveFactor: emissive,
                emissiveTextureIndex: mat.emissiveTexture?.index,
                emissiveStrength: mat.emissiveStrength,
                matcapFactor: VRMLoaderCore.vec3(m.matcapFactor, default: SIMD3<Float>(1, 1, 1)),
                matcapTextureIndex: m.matcapTexture?.index,
                parametricRimColorFactor: VRMLoaderCore.vec3(m.parametricRimColorFactor, default: .zero),
                rimMultiplyTextureIndex: m.rimMultiplyTexture?.index,
                rimLightingMixFactor: m.rimLightingMixFactor ?? 1.0,
                parametricRimFresnelPowerFactor: m.parametricRimFresnelPowerFactor ?? 5.0,
                parametricRimLiftFactor: m.parametricRimLiftFactor ?? 0.0,
                outlineWidthMode: VRMMToonOutlineWidthMode(rawValue: m.outlineWidthMode ?? "none") ?? .none,
                outlineWidthFactor: m.outlineWidthFactor ?? 0.0,
                outlineWidthMultiplyTextureIndex: m.outlineWidthMultiplyTexture?.index,
                outlineColorFactor: VRMLoaderCore.vec3(m.outlineColorFactor, default: .zero),
                outlineLightingMixFactor: m.outlineLightingMixFactor ?? 1.0,
                uvAnimationMaskTextureIndex: m.uvAnimationMaskTexture?.index,
                uvAnimationScrollXSpeedFactor: m.uvAnimationScrollXSpeedFactor ?? 0.0,
                uvAnimationScrollYSpeedFactor: m.uvAnimationScrollYSpeedFactor ?? 0.0,
                uvAnimationRotationSpeedFactor: m.uvAnimationRotationSpeedFactor ?? 0.0,
                textureScale: VRMLoaderCore.vec2(transform?.scale, default: SIMD2<Float>(1, 1)),
                textureOffset: VRMLoaderCore.vec2(transform?.offset, default: .zero),
                textureRotation: transform?.rotation ?? 0.0
            ))
        }

        let stdTransform = pbr?.baseColorTexture?.textureTransform
        let std = VRMStandardMaterial(
            name: mat.name,
            alphaMode: mat.alphaMode,
            alphaCutoff: mat.alphaCutoff,
            doubleSided: mat.doubleSided,
            baseColorFactor: baseColor,
            baseColorTextureIndex: pbr?.baseColorTexture?.index,
            metallicFactor: pbr?.metallicFactor ?? 1.0,
            roughnessFactor: pbr?.roughnessFactor ?? 1.0,
            metallicRoughnessTextureIndex: pbr?.metallicRoughnessTexture?.index,
            normalTextureIndex: mat.normalTexture?.index,
            normalTextureScale: mat.normalTexture?.scale ?? 1.0,
            occlusionTextureIndex: mat.occlusionTexture?.index,
            occlusionStrength: mat.occlusionTexture?.strength ?? 1.0,
            emissiveFactor: emissive,
            emissiveTextureIndex: mat.emissiveTexture?.index,
            emissiveStrength: mat.emissiveStrength,
            isUnlit: mat.isUnlit,
            textureScale: VRMLoaderCore.vec2(stdTransform?.scale, default: SIMD2<Float>(1, 1)),
            textureOffset: VRMLoaderCore.vec2(stdTransform?.offset, default: .zero),
            textureRotation: stdTransform?.rotation ?? 0.0
        )
        return mat.isUnlit ? .unlit(std) : .pbr(std)
    }

    private static func extractNodeConstraints(from gltf: GLTFDocument) -> [VRMNodeConstraint] {
        var result: [VRMNodeConstraint] = []
        for (nodeIndex, node) in gltf.nodes.enumerated() {
            guard let extRaw = node.extensions?["VRMC_node_constraint"],
                  let ext = try? extRaw.decode(VRM1NodeConstraintExtension.self) else {
                continue
            }
            if let roll = ext.constraint.roll, let axis = VRMRollAxis(rawValue: roll.rollAxis) {
                result.append(VRMNodeConstraint(
                    destinationNode: nodeIndex,
                    kind: .roll(source: roll.source, axis: axis, weight: roll.weight ?? 1.0)
                ))
            } else if let aim = ext.constraint.aim, let axis = VRMAimAxis(rawValue: aim.aimAxis) {
                result.append(VRMNodeConstraint(
                    destinationNode: nodeIndex,
                    kind: .aim(source: aim.source, axis: axis, weight: aim.weight ?? 1.0)
                ))
            } else if let rot = ext.constraint.rotation {
                result.append(VRMNodeConstraint(
                    destinationNode: nodeIndex,
                    kind: .rotation(source: rot.source, weight: rot.weight ?? 1.0)
                ))
            }
        }
        return result
    }
}
