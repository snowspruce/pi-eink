import SwiftUI
import Foundation
import PiKit

private final class CachedPlatformImage: NSObject {
    let image: PlatformImage

    init(_ image: PlatformImage) {
        self.image = image
    }
}

/// Fetches message images from `/sessions/{sid}/images/{entryId}/{blockIndex}` and keeps
/// a small in-memory cache so scrolling does not re-download thumbnails.
@MainActor
final class ImageLoader: ObservableObject {
    private let api: APIClient
    private let sessionId: String
    private let cache = NSCache<NSString, CachedPlatformImage>()

    init(api: APIClient, sessionId: String) {
        self.api = api
        self.sessionId = sessionId
        cache.countLimit = 120
    }

    private func key(entryId: String, blockIndex: Int) -> NSString {
        "\(sessionId)|\(entryId)|\(blockIndex)" as NSString
    }

    func cached(entryId: String, blockIndex: Int) -> PlatformImage? {
        cache.object(forKey: key(entryId: entryId, blockIndex: blockIndex))?.image
    }

    func load(entryId: String, blockIndex: Int) async -> PlatformImage? {
        if let cached = cached(entryId: entryId, blockIndex: blockIndex) {
            return cached
        }
        do {
            let payload = try await api.imageData(sessionId: sessionId, entryId: entryId, blockIndex: blockIndex)
            guard let image = PlatformImage(data: payload.data) else { return nil }
            cache.setObject(CachedPlatformImage(image), forKey: key(entryId: entryId, blockIndex: blockIndex))
            return image
        } catch {
            return nil
        }
    }
}
