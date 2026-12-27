# Metadata Pre-Loading, Thumbnails & VRM 1.0 Validation

## Lightweight Metadata & Thumbnail Pre-Loading

When building an avatar picker, file browser, or license confirmation screen, you can inspect a `.vrm` file's version, license metadata, and embedded thumbnail **without** loading the 3D mesh/texture hierarchy into RealityKit.

### Reading from a Local File URL (Partial Disk Read)

`VRMLoaderCore.loadMetadata(contentsOf:)` reads only the GLB JSON chunk and the thumbnail image's `bufferView` byte range using `FileHandle`, avoiding loading multi-megabyte mesh/texture buffers into memory:

```swift
import VRMCore
import VRMCore_SwiftUI
import SwiftUI

let preview = try await VRMLoaderCore.loadMetadata(contentsOf: vrmURL)
print(preview.meta.name, preview.meta.authors, preview.meta.licenseURL ?? "")

// Decode thumbnail to SwiftUI.Image (or CGImage via makeThumbnailCGImage())
if let image = preview.thumbnailImage() {
    image
        .resizable()
        .scaledToFill()
        .frame(width: 72, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 12))
}
```

### Reading from In-Memory `Data` or an Already-Loaded `VRMDocument`

```swift
// From Data
let preview = try await VRMLoaderCore.loadMetadata(data: vrmData)

// From an already-loaded VRMDocument (e.g., entity.vrm?.document)
let rawBytes: Data? = document.readThumbnailImageData()
let cgImage: CGImage? = document.makeThumbnailCGImage()   // VRMCore_SwiftUI
let swiftUIImage: Image? = document.thumbnailImage()      // VRMCore_SwiftUI
```

---

## VRM 1.0 Specification Validation (`VRMValidator`)

`Entity.loadVRM(...)` does not reject avatars on non-fatal specification issues so real-world VRM models remain loadable. To audit an avatar against the VRM 1.0 specification, call `VRMValidator.validate(_:)`:

```swift
import VRMCore

let document = try await VRMLoaderCore.load(contentsOf: vrmURL)
let report = VRMValidator.validate(document)

if !report.isValid {
    for error in report.errors {
        print("[\(error.code)] \(error.message)")
    }
}
```

### Checks Performed

- **Metadata**: empty `name`, empty `authors`, missing `licenseURL`, out-of-bounds `thumbnailImage` index.
- **Humanoid**: missing required bones (15 VRM 1.0 required bones), out-of-bounds node indices, duplicate node assignments across bones, missing dependent optional parents (e.g., `upperChest` requiring `chest`, finger intermediate/distal bones requiring their parent phalanx), invalid parent-child ancestry in the glTF node tree, and non-positive bone scale.
- **Expressions**: out-of-bounds morph target nodes/indices and material indices.
- **FirstPerson**: out-of-bounds `meshAnnotations` node indices and nodes missing meshes.
- **Node Constraints**: out-of-bounds source/destination nodes, self-references, and cyclic dependencies.
- **SpringBone**: chains with fewer than 2 joints, out-of-bounds joint/center/collider/colliderGroup indices, and duplicate joint nodes.
