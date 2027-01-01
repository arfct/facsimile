import CoreGraphics
import Foundation
import zlib

/// The layer a fax carries its marks in: a PNG 1152 pixels wide with a clear
/// ground, from the sheet's top left corner to just under the last mark
/// (docs/plans/2026-12-30-draw-and-stickers.md, "The payload, exactly").
/// Every pixel is clear or one of four grays, which the renderer dithers. It is drawn a band at a time, as the
/// tallest is 1152 x 23,040 and a share extension has little memory.
enum MarksLayer {
    static let width = 1152
    static let maxBytes = 2_000_000
    private static let bandHeight = 512
    /// A height of whole dots at 384 and at 576: the renderer would squeeze any other.
    private static let whole = 6

    /// Nil with no marks.
    static func png(_ marks: Marks) throws -> Data? {
        let scale = CGFloat(width)
        guard !marks.isEmpty else { return nil }
        let height = max(1, Int((marks.bottom * scale / CGFloat(whole)).rounded(.up))) * whole
        let lines = marks.strokes.map(Line.init)
        // Two pixels to a byte, and the filter byte before each row.
        let rowBytes = width / 2 + 1
        var rows = [UInt8](repeating: 0, count: rowBytes * height)
        for top in stride(from: 0, to: height, by: bandHeight) {
            let count = min(bandHeight, height - top)
            let pixels = try band(marks.stickers, lines: lines, top: top, height: count)
            for y in 0..<count {
                for x in 0..<width {
                    let p = (y * width + x) * 4
                    // At least half covered; then the nearest gray.
                    guard pixels[p + 3] >= 128 else { continue }
                    let gray = Int(pixels[p]) * 255 / Int(pixels[p + 3])
                    let index: UInt8 = gray < 43 ? 1 : gray < 128 ? 2 : gray < 213 ? 3 : 4
                    rows[(top + y) * rowBytes + 1 + x / 2] |= x % 2 == 0 ? index << 4 : index
                }
            }
        }
        let data = try encode(rows, height: height)
        guard data.count <= maxBytes else { throw Sender.Failure.photoTooLarge }
        return data
    }

    /// A stroke ready to draw.
    struct Line {
        let bounds: CGRect
        let isWhite: Bool
        let rows: [Int]
        let centers: [(x: Int, y: Int)]

        init(_ stroke: Marks.Stroke) {
            bounds = stroke.bounds
            isWhite = stroke.nib.isWhite
            centers = stroke.centers()
            rows = stroke.points.count == 1 ? stroke.nib.tap : stroke.nib.rows
        }
    }

    /// RGBA, `width` by `height` pixels of the layer from `left`, `top`.
    static func band(_ stickers: [Marks.Placed], lines: [Line], left: Int = 0, top: Int,
                     width: Int = width, height: Int) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let scale = CGFloat(Self.width)
        let area = CGRect(x: CGFloat(left) / scale, y: CGFloat(top) / scale, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        pixels.withUnsafeMutableBufferPointer { buffer in
            for line in lines where line.bounds.intersects(area) {
                let gray: UInt8 = line.isWhite ? 255 : 0
                let half = line.rows.count / 2
                for c in line.centers where c.y + half > top && c.y - half < top + height {
                    for (i, reach) in line.rows.enumerated() {
                        let y = c.y - half + i - top
                        guard y >= 0, y < height else { continue }
                        let from = max(0, c.x - reach - left)
                        for x in from..<max(from, min(width, c.x + reach - left)) {
                            let p = (y * width + x) * 4
                            buffer[p] = gray
                            buffer[p + 1] = gray
                            buffer[p + 2] = gray
                            buffer[p + 3] = 255
                        }
                    }
                }
            }
        }
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setShouldAntialias(false)
            ctx.interpolationQuality = .none
            // CGContext's origin is the bottom left.
            ctx.translateBy(x: CGFloat(-left), y: CGFloat(height + top))
            ctx.scaleBy(x: 1, y: -1)
            for placed in stickers where placed.bounds.intersects(area) {
                ctx.saveGState()
                ctx.translateBy(x: placed.center.x * scale, y: placed.center.y * scale)
                ctx.rotate(by: placed.angle)
                ctx.scaleBy(x: 1, y: -1)
                let size = CGSize(width: placed.size.width * scale, height: placed.size.height * scale)
                ctx.draw(placed.sticker.image, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
                ctx.restoreGState()
            }
            return true
        }
        guard drawn else { throw FaxRenderer.Failure.encode }
        return pixels
    }

    // MARK: PNG

    /// A palette of five, clear and black to white, at 4 bits a pixel. ImageIO
    /// writes no clear palette, and 8 bits a channel is 106 MB at the tallest.
    private static func encode(_ rows: [UInt8], height: Int) throws -> Data {
        var size = compressBound(uLong(rows.count))
        var packed = Data(count: Int(size))
        let status = packed.withUnsafeMutableBytes { out in
            compress2(out.bindMemory(to: Bytef.self).baseAddress, &size, rows, uLong(rows.count), Z_DEFAULT_COMPRESSION)
        }
        guard status == Z_OK else { throw FaxRenderer.Failure.encode }
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // 4 bits, a palette, no interlace.
        png.append(chunk("IHDR", be(width) + be(height) + [4, 3, 0, 0, 0]))
        png.append(chunk("PLTE", [UInt8]([255, 0, 85, 170, 255].flatMap { [$0, $0, $0] })))
        png.append(chunk("tRNS", [0]))
        png.append(chunk("IDAT", packed.prefix(Int(size))))
        png.append(chunk("IEND", []))
        return png
    }

    private static func be(_ n: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(n).bigEndian) { Array($0) } }

    private static func chunk(_ type: String, _ body: some Sequence<UInt8>) -> Data {
        let named = Array(type.utf8) + Array(body)
        let sum = crc32(0, named, uInt(named.count))
        return Data(be(named.count - 4) + named + be(Int(sum)))
    }
}
