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

        /// Whether any dot is black.
        var hasInk: Bool { pixels.contains(0) }
    }

    /// Makes a `width` x `height` bitmap of `image` on white: each dot is the
    /// average of the block of capture pixels it covers (the capture is at the
    /// screen's scale, 3x or 2x), black when that average is below `cutoff`,
    /// so a dot is black when ink covers about half of it, as a browser
    /// drawing at one pixel per dot would cut it.
    static func bitmap(from image: CGImage, width: Int, height: Int, cutoff: UInt8 = 128) -> Bitmap? {
        guard width > 0, height > 0, image.width > 0 else { return nil }
        let scale = max(1, Int((Double(image.width) / Double(width)).rounded()))
        let w = width * scale, h = height * scale
        guard let grey = draw(image, width: w, height: h) else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        if scale == 1 {
            pixels = grey
        } else {
            let area = scale * scale
            for y in 0..<height {
                for x in 0..<width {
                    var sum = 0
                    for dy in 0..<scale {
                        let row = (y * scale + dy) * w + x * scale
                        for dx in 0..<scale { sum += Int(grey[row + dx]) }
                    }
                    pixels[y * width + x] = UInt8(sum / area)
                }
            }
        }
        apply(&pixels, cutoff: cutoff)
        return Bitmap(width: width, height: height, pixels: pixels)
    }

    /// `image` drawn top-aligned and scaled to `width` across, into a grey
    /// canvas of `width` x `height` on white.
    private static func draw(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = image.width == width ? .none : .high
            // CGContext's origin is the bottom left; draw so row 0 is the top.
            let scale = CGFloat(width) / CGFloat(image.width)
            let drawHeight = CGFloat(image.height) * scale
            ctx.draw(image, in: CGRect(x: 0, y: CGFloat(height) - drawHeight, width: CGFloat(width), height: drawHeight))
            return true
        }
        return drawn ? pixels : nil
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
