import Foundation

#if DEBUG
/// Debug builds: stored bands that find how much the printer stores before
/// printing. Up to 48 KB a test sends two GS ( L bands of one size, each
/// followed by its print command; from 64 KB, one band. A printer that holds
/// a whole band prints one burst a band. Each strip prints its name, a black
/// bar 8 rows tall at the top of each band and at the end, a 4-dot border on
/// each side, and END. docs/plans/2026-12-13-fast-multi-printer.md, "Buffer test".
enum BufferTest: Int, CaseIterable, Identifiable {
    case kb16 = 16
    case kb24 = 24
    case kb32 = 32
    case kb48 = 48
    /// From 64 KB up, one band, not a pair: a 162 KB pair is 562 mm of paper.
    /// Over 65,535 bytes the band goes in GS 8 L (32-bit p), not GS ( L.
    case kb64 = 64
    case kb96 = 96
    case kb128 = 128
    case kb162 = 162
    /// The 64 KB band again, with text-dense rows: blocks of 5 × 7 dots on,
    /// as in a line of type, about 40% black. Against `kb64` (mostly white)
    /// it shows whether dark rows, not the buffer, slow the paper.
    case kb64Dark = 640

    var id: Int { rawValue }

    /// The band size in KB.
    var kb: Int { self == .kb64Dark ? 64 : rawValue }

    var bands: Int { kb >= 64 ? 1 : 2 }

    static let rowBytes = 72

    /// Rows a band: the most multiple of 8 rows whose data fits the size.
    var bandRows: Int {
        self == .kb162 ? 2_250 : RasterJobs.bandRows(rowBytes: Self.rowBytes, bufferBytes: kb * 1024)
    }
    var rows: Int { bands * bandRows }
    var bandBytes: Int { bandRows * Self.rowBytes }

    var label: String {
        if self == .kb64Dark { return "ONE 64 KB BAND, DARK" }
        return bands == 2 ? "PAIR OF \(kb) KB BANDS" : "ONE \(kb) KB BAND"
    }

    /// The image, `rowBytes` × 2 bands, 1 = black.
    var pattern: [UInt8] {
        var out = [UInt8](repeating: 0, count: rows * Self.rowBytes)
        let dots = Self.rowBytes * 8
        for y in 0..<rows {
            let base = y * Self.rowBytes
            if y % bandRows < 8 || y >= rows - 8 {
                for i in 0..<Self.rowBytes { out[base + i] = 0xFF }
                continue
            }
            if self == .kb64Dark {
                // Lines of type: 7 rows of glyphs 5 dots wide every 6, then 5 rows of gap.
                if (y % 12) < 7 {
                    for x in 4..<(dots - 4) where x % 6 < 5 && (x / 6 + y / 12) % 7 != 0 {
                        out[base + x / 8] |= 0x80 >> UInt8(x % 8)
                    }
                }
            }
            out[base] |= 0xF0
            out[base + Self.rowBytes - 1] |= 0x0F
            let x = y % dots
            out[base + x / 8] |= 0x80 >> UInt8(x % 8)
        }
        return out
    }

    static func text(_ s: String) -> [UInt8] { Array(s.utf8) + [0x0A] }

    /// GS 8 L fn 112: store a raster in the print buffer, p 32 bits.
    static func storeLong(_ data: [UInt8], rowBytes: Int, height: Int) -> [UInt8] {
        let p = 10 + data.count
        let dots = rowBytes * 8
        return [0x1D, 0x38, 0x4C, UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF), UInt8((p >> 24) & 0xFF),
                0x30, 0x70, 0x30, 0x01, 0x01, 0x31,
                UInt8(dots & 0xFF), UInt8(dots >> 8), UInt8(height & 0xFF), UInt8(height >> 8)] + data
    }

    private var body: [UInt8] {
        let image = pattern
        if 10 + bandBytes > 0xFFFF {
            return Self.storeLong(image, rowBytes: Self.rowBytes, height: rows) + RasterJobs.printStored
        }
        return RasterJobs.storedBands(rows: image, rowBytes: Self.rowBytes, height: rows, bandRows: bandRows)
    }

    /// Reset, the name, the bands, END, then feed and cut.
    var job: [UInt8] {
        RasterJobs.receiptHeader
            + Self.text("\(label): \(bandRows) ROWS, \(bandBytes) BYTES EACH")
            + body
            + Self.text("END \(label)")
            + RasterJobs.receiptFooter
    }
}
#endif
