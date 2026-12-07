import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("VRMExporter Round-Trip Tests")
struct VRMExporterTests {
    @Test func exportsVRMDocumentToValidVRM1GLBAndRoundTrips() throws {
        // Start with a VRM 0.x document, migrate to VRMDocument, export as VRM 1.0, and reload!
        let vrm0JSON = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "Hips", "children": [1] },
            { "name": "Head", "children": [2] },
            { "name": "HairRoot", "children": [3] },
            { "name": "HairTip" }
          ],
          "materials": [
            { "name": "FaceMat", "pbrMetallicRoughness": { "baseColorFactor": [1, 0.9, 0.8, 1] } }
          ],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": {
                "title": "ExportedFox",
                "version": "2.0",
                "author": "Noppe",
                "allowedUserName": "Everyone"
              },
              "humanoid": {
                "humanBones": [
                  { "bone": "hips", "node": 0 },
                  { "bone": "head", "node": 1 }
                ]
              },
              "secondaryAnimation": {
                "boneGroups": [
                  { "comment": "Hair", "stiffiness": 1.1, "dragForce": 0.4, "bones": [2] }
                ],
                "colliderGroups": []
              },
              "materialProperties": [
                {
                  "name": "FaceMat",
                  "shader": "VRM/MToon",
                  "floatProperties": { "_ShadeToony": 0.9, "_ShadeShift": -0.1 },
                  "vectorProperties": { "_ShadeColor": [0.7, 0.6, 0.6, 1.0] }
                }
              ]
            }
          }
        }
        """

        let loadedVRM0 = try VRMLoaderCore.load(data: GLBWriter.write(json: Data(vrm0JSON.utf8)))
        #expect(loadedVRM0.version.isVRM0 == true)

        let exportedBytes = try VRMExporter.exportVRM1(document: loadedVRM0)
        let reloaded = try VRMLoaderCore.load(data: exportedBytes)

        #expect(reloaded.version == .vrm1(specVersion: "1.0"))
        #expect(reloaded.requiresVRM0CoordinateConversion == false)
        #expect(reloaded.meta.name == "ExportedFox")
        #expect(reloaded.meta.authors == ["Noppe"])
        #expect(reloaded.humanoid.nodeIndex(for: .hips) == 0)
        #expect(reloaded.humanoid.nodeIndex(for: .head) == 1)
        #expect(reloaded.springBone.springs.count == 1)
        #expect(reloaded.springBone.springs[0].joints.map(\.node) == [2, 3])
        if case .mtoon(let mtoon) = reloaded.materials.first {
            #expect(abs(mtoon.shadeColorFactor.x - 0.7) < 1e-4)
        } else {
            Issue.record("Expected exported VRMC_materials_mtoon")
        }
    }
}
