import Foundation
import Testing
import VRMCore
import VRMCore_SwiftUI

@Suite("VRMCore_SwiftUI Thumbnail Tests")
struct VRMThumbnailImageTests {
    private static let samplePNGData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    @Test("VRMMetadataPreview decodes PNG thumbnail to CGImage and SwiftUI Image on Apple platforms")
    func testThumbnailDecoding() {
        let preview = VRMMetadataPreview(
            version: .vrm1(specVersion: "1.0"),
            meta: VRMMeta(name: "Thumb Test"),
            thumbnailImageData: Self.samplePNGData,
            thumbnailMimeType: "image/png"
        )
        #expect(preview.thumbnailImageData == Self.samplePNGData)

        #if canImport(SwiftUI) && canImport(ImageIO) && canImport(CoreGraphics)
        let cgImage = preview.makeThumbnailCGImage()
        #expect(cgImage != nil)
        #expect(cgImage?.width == 1)
        #expect(cgImage?.height == 1)
        #expect(preview.thumbnailImage() != nil)

        let emptyPreview = VRMMetadataPreview(
            version: .vrm1(specVersion: "1.0"),
            meta: VRMMeta(name: "No Thumb")
        )
        #expect(emptyPreview.makeThumbnailCGImage() == nil)
        #expect(emptyPreview.thumbnailImage() == nil)
        #endif
    }
}
