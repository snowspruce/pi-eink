import SwiftUI
import Foundation
import CoreGraphics
import PiKit

private final class CachedPlatformImage: NSObject {
    let image: PlatformImage

    init(_ image: PlatformImage) {
        self.image = image
    }
}

extension PlatformImage {
    /// Wrap a decoded `CGImage` without copying the bitmap.
    static func from(cgImage: CGImage) -> PlatformImage {
        #if os(iOS)
        return UIImage(cgImage: cgImage)
        #else
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }
}

/// Fetches message images from `/sessions/{sid}/images/{entryId}/{blockIndex}` and keeps
/// a small in-memory cache so scrolling does not re-download thumbnails.
///
/// Decoding runs off the main thread and downsampled: decoding a multi-megapixel photo
/// at full size on the main actor stalls scrolling, and holding full bitmaps for every
/// visible image balloons memory. The full-resolution bitmap is only decoded when the
/// fullscreen viewer opens an image.
@MainActor
final class ImageLoader: ObservableObject {
    /// Longest edge for transcript thumbnails: rows draw at ≤280pt wide, so 900px
    /// covers 3x displays without keeping a multi-megapixel bitmap per image.
    static let thumbnailMaxPixel = 900

    private let api: APIClient
    private let sessionId: String
    private let cache = NSCache<NSString, CachedPlatformImage>()
    private let fullCache = NSCache<NSString, CachedPlatformImage>()

    init(api: APIClient, sessionId: String) {
        self.api = api
        self.sessionId = sessionId
        cache.countLimit = 120
        cache.totalCostLimit = 64 * 1024 * 1024
        fullCache.countLimit = 6
        fullCache.totalCostLimit = 96 * 1024 * 1024
    }

    private func key(entryId: String, blockIndex: Int) -> NSString {
        "\(sessionId)|\(entryId)|\(blockIndex)" as NSString
    }

    func cached(entryId: String, blockIndex: Int) -> PlatformImage? {
        cache.object(forKey: key(entryId: entryId, blockIndex: blockIndex))?.image
    }

    func load(entryId: String, blockIndex: Int) async -> PlatformImage? {
        let key = key(entryId: entryId, blockIndex: blockIndex)
        if let cached = cache.object(forKey: key)?.image {
            return cached
        }
        do {
            let payload = try await api.imageData(sessionId: sessionId, entryId: entryId, blockIndex: blockIndex)
            guard let decoded = await Self.decodeThumbnail(payload.data), !Task.isCancelled else { return nil }
            let image = PlatformImage.from(cgImage: decoded.cgImage)
            cache.setObject(CachedPlatformImage(image), forKey: key, cost: decoded.cost)
            return image
        } catch {
            return nil
        }
    }

    /// Full-resolution decode for the fullscreen viewer, fetched lazily on open.
    func loadFull(entryId: String, blockIndex: Int) async -> PlatformImage? {
        let key = key(entryId: entryId, blockIndex: blockIndex)
        if let cached = fullCache.object(forKey: key)?.image {
            return cached
        }
        do {
            let payload = try await api.imageData(sessionId: sessionId, entryId: entryId, blockIndex: blockIndex)
            guard let decoded = await Self.decodeFull(payload.data), !Task.isCancelled else { return nil }
            let image = PlatformImage.from(cgImage: decoded.cgImage)
            fullCache.setObject(CachedPlatformImage(image), forKey: key, cost: decoded.cost)
            return image
        } catch {
            return nil
        }
    }

    private struct Decoded: @unchecked Sendable {
        let cgImage: CGImage
        let cost: Int
    }

    private nonisolated static func decodeThumbnail(_ data: Data) async -> Decoded? {
        await Task.detached(priority: .userInitiated) {
            guard let cg = ImageCompression.decodeThumbnail(data: data, maxPixelSize: thumbnailMaxPixel) else {
                return nil
            }
            return Decoded(cgImage: cg, cost: cg.width * cg.height * 4)
        }.value
    }

    private nonisolated static func decodeFull(_ data: Data) async -> Decoded? {
        await Task.detached(priority: .userInitiated) {
            guard let cg = ImageCompression.decodeFull(data: data) else { return nil }
            return Decoded(cgImage: cg, cost: cg.width * cg.height * 4)
        }.value
    }
}
