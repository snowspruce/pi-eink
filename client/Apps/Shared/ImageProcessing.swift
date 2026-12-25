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
            DSIconView(icon: .photo, size: .title)
                .foregroundStyle(Color.piTextSecondary)
        }
    }
}

/// Client-side image preparation for upload: EXIF-rotated downscale (max edge 1280)
/// and iterative JPEG re-encode until base64 fits the API limit (1_250_000 chars,
/// safely under `viewer/api.py` `_MAX_IMAGE_B64`). Logic lives in PiKit so the same
/// code is unit-tested on macOS and shared with iOS.
import PiKit

enum ImageProcessing {
    static let maxDimension: CGFloat = ImageCompression.defaultMaxDimension
    static let jpegQuality: CGFloat = 0.82
    /// Pre-flight cap for the raw picked file (20 MB).
    static let maxBytes = 20 * 1024 * 1024
    /// Must stay <= viewer/api.py `_MAX_IMAGE_B64` (1_300_000) with JSON/form overhead.
    static let maxBase64Count: Int = ImageCompression.defaultTargetBase64Count

    struct Output {
        let data: Data
        let pixelSize: CGSize
        let base64Count: Int
    }

    static func compressForUpload(data: Data) -> Output? {
        guard data.count <= maxBytes else { return nil }
        guard let out = ImageCompression.compress(
            data: data,
            maxDimension: maxDimension,
            targetBase64Count: maxBase64Count
        ) else { return nil }
        return Output(
            data: out.data,
            pixelSize: CGSize(width: out.pixelWidth, height: out.pixelHeight),
            base64Count: out.base64Count
        )
    }
}
