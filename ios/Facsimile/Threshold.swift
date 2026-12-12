import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes a capture pure black and white. The renderer's stylesheets already
/// draw in black and white; this catches a browser that ignores them and the
/// grey a snapshot can add at edges.
enum Threshold {
    struct Bitmap: Sendable {
        var width: Int
        var height: Int
        /// One byte per pixel, 0 or 255, row by row.
        var pixels: [UInt8]
    }

    /// Draws `image` into a `width` x `height` grey canvas on white, then sets
    /// each pixel at or above `cutoff` to white and the rest to black.
    static func bitmap(from image: CGImage, width: Int, height: Int, cutoff: UInt8 = 128) -> Bitmap? {
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // The capture may be at the screen's scale; average it down to one
            // pixel per CSS pixel, then cut.
            ctx.interpolationQuality = .high
            // CGContext's origin is the bottom left; draw so row 0 is the top.
            let h = CGFloat(height)
            let scale = CGFloat(width) / CGFloat(image.width)
            let drawHeight = CGFloat(image.height) * scale
            ctx.draw(image, in: CGRect(x: 0, y: h - drawHeight, width: CGFloat(width), height: drawHeight))
            return true
        }
        guard drawn else { return nil }
        apply(&pixels, cutoff: cutoff)
        return Bitmap(width: width, height: height, pixels: pixels)
    }

    static func apply(_ pixels: inout [UInt8], cutoff: UInt8 = 128) {
        for i in pixels.indices {
            pixels[i] = pixels[i] >= cutoff ? 255 : 0
        }
    }

    static func cgImage(_ bitmap: Bitmap) -> CGImage? {
        let data = Data(bitmap.pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: bitmap.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// An 8-bit greyscale PNG holding only 0 and 255.
    static func png(_ bitmap: Bitmap) -> Data? {
        guard let image = cgImage(bitmap) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
