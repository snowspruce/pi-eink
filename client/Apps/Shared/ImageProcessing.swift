import SwiftUI
import Foundation
import ImageIO
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
typealias PlatformImage = UIImage
#elseif os(macOS)
import AppKit
typealias PlatformImage = NSImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

struct ImageDataPreview: View {
    let data: Data

    var body: some View {
        if let image = PlatformImage(data: data) {
            Image(platformImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
        }
    }
}

/// Client-side image preparation for upload: EXIF-rotated downscale to a max edge of
/// 1280 px and JPEG re-encode at quality 0.82. Uses ImageIO/CoreGraphics so the same
/// code path runs on iOS and macOS without depending on UIKit.
enum ImageProcessing {
    static let maxDimension: CGFloat = 1280
    static let jpegQuality: CGFloat = 0.82
    /// Pre-flight cap for the picked/compressed image (20 MB).
    static let maxBytes = 20 * 1024 * 1024

    struct Output {
        let data: Data
        let pixelSize: CGSize
        let base64Count: Int
    }

    static func compressForUpload(
        data: Data,
        maxDimension: CGFloat = ImageProcessing.maxDimension,
        quality: CGFloat = ImageProcessing.jpegQuality
    ) -> Output? {
        guard !data.isEmpty else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let finalImage: CGImage
        if CGFloat(max(thumbnail.width, thumbnail.height)) > maxDimension + 1 {
            guard let scaled = downscale(thumbnail, maxDimension: maxDimension) else { return nil }
            finalImage = scaled
        } else {
            finalImage = thumbnail
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(destination, finalImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let jpeg = output as Data
        let size = CGSize(width: finalImage.width, height: finalImage.height)
        let base64Count = ((jpeg.count + 2) / 3) * 4
        return Output(data: jpeg, pixelSize: size, base64Count: base64Count)
    }

    private static func downscale(_ image: CGImage, maxDimension: CGFloat) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let longest = max(width, height)
        guard longest > 0 else { return nil }
        let ratio = min(1, maxDimension / longest)
        let targetWidth = max(1, Int((width * ratio).rounded()))
        let targetHeight = max(1, Int((height * ratio).rounded()))
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }
}
