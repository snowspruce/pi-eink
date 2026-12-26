import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// EXIF-aware downscale + iterative JPEG re-encode so the upload stays inside the
/// server's base64 limit (`viewer/api.py` `_MAX_IMAGE_B64` = 1_300_000). Shared by
/// iOS and macOS without UIKit/AppKit.
public enum ImageCompression {
    public static let defaultMaxDimension: CGFloat = 1280
    public static let defaultTargetBase64Count = 1_250_000

    public struct Output: Sendable, Equatable {
        public let data: Data
        public let pixelWidth: Int
        public let pixelHeight: Int

        public init(data: Data, pixelWidth: Int, pixelHeight: Int) {
            self.data = data
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
        }

        public var base64Count: Int { ((data.count + 2) / 3) * 4 }
    }

    /// Returns nil for undecodable input or when no encoding fits `targetBase64Count`.
    public static func compress(
        data: Data,
        maxDimension: CGFloat = ImageCompression.defaultMaxDimension,
        targetBase64Count: Int = ImageCompression.defaultTargetBase64Count
    ) -> Output? {
        guard !data.isEmpty, targetBase64Count > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxDimension),
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        var dimension = maxDimension
        var quality: CGFloat = 0.82
        var last: Output?
        for attempt in 0..<8 {
            guard let image = resized(thumbnail, maxDimension: dimension),
                  let encoded = encodeJPEG(image, quality: quality)
            else { break }
            let out = Output(data: encoded, pixelWidth: image.width, pixelHeight: image.height)
            if out.base64Count <= targetBase64Count {
                return out
            }
            last = out
            if attempt < 2 {
                quality = max(0.55, quality - 0.12)
            } else {
                dimension = max(320, dimension * 0.75)
                quality = max(0.5, quality - 0.08)
            }
        }
        // Last resort: return nil so the caller shows "image too large" instead of
        // sending a payload the server will reject with 413.
        _ = last
        return nil
    }

    /// Decode a thumbnail for transcript display without inflating the full bitmap.
    ///
    /// Photos in a transcript are drawn into at most ~280pt boxes, so decoding a
    /// 12 MP JPEG at full size just to scale it down wastes memory and main-thread
    /// time. `CGImageSourceCreateThumbnailAtIndex` decodes directly at the target
    /// size (honoring EXIF orientation). Safe to call off the main thread.
    public static func decodeThumbnail(data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty, maxPixelSize > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Decode the full-resolution bitmap for the fullscreen viewer. Safe to call off
    /// the main thread.
    public static func decodeFull(data: Data) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    private static func resized(_ image: CGImage, maxDimension: CGFloat) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let longest = max(width, height)
        guard longest > 0, maxDimension > 0 else { return nil }
        if longest <= maxDimension + 1 { return image }
        let ratio = maxDimension / longest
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
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
