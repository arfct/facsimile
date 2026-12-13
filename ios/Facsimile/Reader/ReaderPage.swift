import CoreGraphics
import Foundation

/// The page a CrossPoint e-reader shows as its sleep screen
/// (docs/plans/2026-12-13-crosspoint.md): 480x800, the X4's panel in
/// portrait, as an uncompressed 1-bit BMP.
enum ReaderPage {
    static let width = 480
    static let height = 800
    /// 14-byte file header, 40-byte info header, two palette entries.
    static let headerBytes = 62
    static let rowBytes = (width + 31) / 32 * 4
    static let fileBytes = headerBytes + rowBytes * height

    /// The fax's top 800 rows, or the whole fax at the top on white. A
    /// bitmap of another width is scaled to 480 first.
    static func compose(_ fax: Threshold.Bitmap) -> Threshold.Bitmap {
        var source = fax
        if fax.width != width, let cg = Threshold.cgImage(fax) {
            let h = max(1, Int((Double(fax.height) * Double(width) / Double(fax.width)).rounded()))
            source = Threshold.bitmap(from: cg, width: width, height: h) ?? fax
        }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let rows = min(height, source.height)
        let cols = min(width, source.width)
        for y in 0..<rows {
            for x in 0..<cols {
                pixels[y * width + x] = source.pixels[y * source.width + x]
            }
        }
        return Threshold.Bitmap(width: width, height: height, pixels: pixels)
    }

    /// A bottom-up 1-bit BMP. Palette entry 0 is black, 1 is white; a pixel
    /// below 128 is black.
    static func bmp(_ page: Threshold.Bitmap) -> Data {
        precondition(page.width == width && page.height == height)
        var out = Data(capacity: fileBytes)
        func u16(_ v: Int) { out.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
        func u32(_ v: Int) { u16(v & 0xffff); u16(v >> 16 & 0xffff) }
        out.append(contentsOf: [0x42, 0x4d])  // "BM"
        u32(fileBytes)
        u32(0)
        u32(headerBytes)
        u32(40)
        u32(width)
        u32(height)  // positive: rows run bottom to top
        u16(1)  // planes
        u16(1)  // bits per pixel
        u32(0)  // BI_RGB
        u32(rowBytes * height)
        u32(2835)  // 72 dpi; the reader ignores it
        u32(2835)
        u32(2)  // colours used
        u32(2)
        out.append(contentsOf: [0, 0, 0, 0, 0xff, 0xff, 0xff, 0])
        var row = [UInt8](repeating: 0, count: rowBytes)
        for y in stride(from: height - 1, through: 0, by: -1) {
            for i in row.indices { row[i] = 0 }
            for x in 0..<width where page.pixels[y * width + x] >= 128 {
                row[x >> 3] |= 0x80 >> UInt8(x & 7)
            }
            out.append(contentsOf: row)
        }
        return out
    }
}
