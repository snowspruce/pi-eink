import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PiKit

final class ImageCompressionTests: XCTestCase {
    private func makeTestJPEG(width: Int = 1600, height: Int = 1200) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt32 = 0x12345678
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 1664525 &+ 1013904223
            pixels[i] = UInt8((seed >> 24) & 0xFF)
            pixels[i + 1] = UInt8((seed >> 16) & 0xFF)
            pixels[i + 2] = UInt8((seed >> 8) & 0xFF)
            pixels[i + 3] = 255
        }
        var jpeg = Data()
        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: bitmapInfo
            ), let image = ctx.makeImage() else { return }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                out, UTType.jpeg.identifier as CFString, 1, nil
            ) else { return }
            CGImageDestinationAddImage(
                dest, image,
                [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary
            )
            if CGImageDestinationFinalize(dest) {
                jpeg = out as Data
            }
        }
        XCTAssertFalse(jpeg.isEmpty)
        return jpeg
    }

    func testCompressFitsTargetBase64AndDimensions() throws {
        let raw = makeTestJPEG()
        let out = try XCTUnwrap(ImageCompression.compress(data: raw, targetBase64Count: 1_250_000))
        XCTAssertLessThanOrEqual(out.base64Count, 1_250_000)
        XCTAssertLessThanOrEqual(max(out.pixelWidth, out.pixelHeight), 1280)
        XCTAssertGreaterThan(out.data.count, 0)
        // JPEG magic bytes
        XCTAssertEqual(Array(out.data.prefix(2)), [0xFF, 0xD8])
    }

    func testSmallImagePasses() throws {
        let raw = makeTestJPEG(width: 200, height: 150)
        let out = try XCTUnwrap(ImageCompression.compress(data: raw))
        XCTAssertLessThanOrEqual(out.base64Count, ImageCompression.defaultTargetBase64Count)
        XCTAssertLessThanOrEqual(max(out.pixelWidth, out.pixelHeight), 200)
    }

    func testInvalidDataReturnsNil() {
        XCTAssertNil(ImageCompression.compress(data: Data()))
        XCTAssertNil(ImageCompression.compress(data: Data("not an image".utf8)))
    }

    func testDecodeThumbnailDownsamplesAndKeepsAspect() throws {
        let raw = makeTestJPEG(width: 1600, height: 1200)
        let thumb = try XCTUnwrap(ImageCompression.decodeThumbnail(data: raw, maxPixelSize: 400))
        XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 400)
        XCTAssertGreaterThan(max(thumb.width, thumb.height), 200)
        // 1600x1200 (4:3) stays landscape after downsampling.
        XCTAssertGreaterThan(thumb.width, thumb.height)
        let ratio = Double(thumb.width) / Double(thumb.height)
        XCTAssertEqual(ratio, 4.0 / 3.0, accuracy: 0.05)
    }

    func testDecodeThumbnailDoesNotUpscaleSmallImages() throws {
        let raw = makeTestJPEG(width: 200, height: 150)
        let thumb = try XCTUnwrap(ImageCompression.decodeThumbnail(data: raw, maxPixelSize: 900))
        XCTAssertEqual(max(thumb.width, thumb.height), 200)
    }

    func testDecodeFullKeepsOriginalDimensions() throws {
        let raw = makeTestJPEG(width: 640, height: 480)
        let full = try XCTUnwrap(ImageCompression.decodeFull(data: raw))
        XCTAssertEqual(full.width, 640)
        XCTAssertEqual(full.height, 480)
    }

    func testDecodeThumbnailRejectsInvalidInput() {
        XCTAssertNil(ImageCompression.decodeThumbnail(data: Data(), maxPixelSize: 400))
        XCTAssertNil(ImageCompression.decodeThumbnail(data: Data("not-an-image".utf8), maxPixelSize: 400))
        XCTAssertNil(ImageCompression.decodeThumbnail(data: Data("not-an-image".utf8), maxPixelSize: 0))
        XCTAssertNil(ImageCompression.decodeFull(data: Data()))
        XCTAssertNil(ImageCompression.decodeFull(data: Data("not-an-image".utf8)))
    }
}
