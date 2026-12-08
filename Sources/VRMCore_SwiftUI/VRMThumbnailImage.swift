#if canImport(SwiftUI) && canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import VRMCore

private func decodeVRMThumbnailCGImage(from data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
        return nil
    }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

public extension VRMMetadataPreview {
    /// Decodes the embedded thumbnail image bytes into a `CGImage` using ImageIO.
    func makeThumbnailCGImage() -> CGImage? {
        guard let thumbnailImageData else { return nil }
        return decodeVRMThumbnailCGImage(from: thumbnailImageData)
    }

    /// Decodes the embedded thumbnail image bytes into a SwiftUI `Image`.
    func thumbnailImage() -> Image? {
        guard let cgImage = makeThumbnailCGImage() else { return nil }
        return Image(cgImage, scale: 1.0, label: Text(meta.name))
    }
}

public extension VRMDocument {
    /// Decodes the avatar's embedded thumbnail image into a `CGImage` using ImageIO.
    func makeThumbnailCGImage() -> CGImage? {
        guard let data = readThumbnailImageData() else { return nil }
        return decodeVRMThumbnailCGImage(from: data)
    }

    /// Decodes the avatar's embedded thumbnail image into a SwiftUI `Image`.
    func thumbnailImage() -> Image? {
        guard let cgImage = makeThumbnailCGImage() else { return nil }
        return Image(cgImage, scale: 1.0, label: Text(meta.name))
    }
}
#endif
