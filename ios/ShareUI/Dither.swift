import UIKit

/// A photo as the fax prints it: Atkinson-dithered to 1-bit, as the renderer
/// does (`server/public/render/render.js`, `drawPhoto`), so the FAX sheet can
/// show it in black and white before it is sent.
enum Dither {
    /// The width the renderer gives a photo on a 384-dot machine: the sheet
    /// less its 8-dot padding on each side. The recipient's machine may be
    /// wider; most are 384.
    static let previewDots = 368

    /// `image` drawn `width` pixels wide on white, then dithered.
    static func atkinson(_ image: UIImage, width: Int = previewDots) -> UIImage? {
        guard let cg = image.cgImage ?? image.preparingForDisplay()?.cgImage else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0, width > 0 else { return nil }
        let height = max(1, Int((size.height * CGFloat(width) / size.width).rounded()))
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .high
            // Draw through UIKit so the photo's orientation is honoured.
            UIGraphicsPushContext(ctx)
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            UIImage(cgImage: cg, scale: 1, orientation: image.imageOrientation)
                .draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            UIGraphicsPopContext()
            return true
        }
        guard drawn else { return nil }
        let pixels = atkinson(rgba: rgba, width: width, height: height)
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let out = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: out, scale: 1, orientation: .up)
    }

    /// RGBA pixels, row by row, to one byte each of 0 or 255: the luminance
    /// and error spread of `render.js`.
    static func atkinson(rgba: [UInt8], width: Int, height: Int) -> [UInt8] {
        let n = width * height
        var lum = [Float](repeating: 255, count: n)
        for i in 0..<n {
            lum[i] = 0.2126 * Float(rgba[i * 4]) + 0.7152 * Float(rgba[i * 4 + 1]) + 0.0722 * Float(rgba[i * 4 + 2])
        }
        let spread = [(1, 0), (2, 0), (-1, 1), (0, 1), (1, 1), (0, 2)]
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let old = lum[i]
                let v: Float = old < 128 ? 0 : 255
                let err = (old - v) / 8
                lum[i] = v
                for (dx, dy) in spread {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, nx < width, ny < height { lum[ny * width + nx] += err }
                }
            }
        }
        return lum.map { $0 < 128 ? 0 : 255 }
    }
}
