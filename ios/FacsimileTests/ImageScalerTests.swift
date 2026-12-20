import Testing
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import Facsimile

struct ImageScalerTests {
    /// A JPEG of the given pixel size, with an EXIF orientation.
    private func jpeg(width: Int, height: Int, orientation: Int = 1) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(UIColor.gray.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    @Test func a48MegapixelPhotoDecodesSmall() throws {
        let data = jpeg(width: 8064, height: 6048)
        let image = try #require(ImageScaler.thumbnail(data))
        #expect(image.size == CGSize(width: 576, height: 432))
        #expect(try #require(ImageScaler.jpeg(image)).count <= ImageScaler.maxBytes)
    }

    @Test func portraitPhotoComesOutUpright() throws {
        let image = try #require(ImageScaler.thumbnail(jpeg(width: 4032, height: 3024, orientation: 6)))
        #expect(image.size == CGSize(width: 576, height: 768))
    }

    @Test func tallScreenshotKeepsItsWidth() throws {
        let image = try #require(ImageScaler.thumbnail(jpeg(width: 1179, height: 20000)))
        #expect(image.size.width == 576)
        #expect(abs(image.size.height - 9771) <= 1)
    }

    @Test func smallImageIsNotEnlarged() throws {
        let image = try #require(ImageScaler.thumbnail(jpeg(width: 300, height: 200)))
        #expect(image.size == CGSize(width: 300, height: 200))
    }

    /// The crop's source: three times the printed width, upright.
    @Test func sourceDecodesAt1728() throws {
        let image = try #require(ImageScaler.source(jpeg(width: 8064, height: 6048)))
        #expect(image.size == CGSize(width: 1728, height: 1296))
        let portrait = try #require(ImageScaler.source(jpeg(width: 4032, height: 3024, orientation: 6)))
        #expect(portrait.size == CGSize(width: 1728, height: 2304))
        #expect(ImageScaler.source(Data("hello".utf8)) == nil)
    }

    @Test func notAnImage() {
        #expect(ImageScaler.thumbnail(Data("hello".utf8)) == nil)
    }
}
