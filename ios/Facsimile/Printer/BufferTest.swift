import Foundation

#if DEBUG
/// Debug builds: pairs of stored bands that find how much the printer
/// stores before printing. Each test sends two GS ( L bands of one size,
/// each followed by its print command; a printer that holds a whole band
/// prints the test in exactly two bursts. Each strip prints its name, a black
/// bar 8 rows tall at the top of each band and at the end, a 4-dot border on
/// each side, and END. docs/plans/2026-12-13-fast-multi-printer.md, "Buffer test".
enum BufferTest: Int, CaseIterable, Identifiable {
    case kb16 = 16
    case kb24 = 24
    case kb32 = 32
    case kb48 = 48

    var id: Int { rawValue }

    static let rowBytes = 72

    /// Rows a band: the most multiple of 8 rows whose data fits the size.
    var bandRows: Int { RasterJobs.bandRows(rowBytes: Self.rowBytes, bufferBytes: rawValue * 1024) }
    var rows: Int { 2 * bandRows }
    var bandBytes: Int { bandRows * Self.rowBytes }

    var label: String { "PAIR OF \(rawValue) KB BANDS" }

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
            out[base] |= 0xF0
            out[base + Self.rowBytes - 1] |= 0x0F
            let x = y % dots
            out[base + x / 8] |= 0x80 >> UInt8(x % 8)
        }
        return out
    }

    static func text(_ s: String) -> [UInt8] { Array(s.utf8) + [0x0A] }

    /// Reset, the name, the two bands, END, then feed and cut.
    var job: [UInt8] {
        RasterJobs.receiptHeader
            + Self.text("\(label): \(bandRows) ROWS, \(bandBytes) BYTES EACH")
            + RasterJobs.storedBands(rows: pattern, rowBytes: Self.rowBytes, height: rows, bandRows: bandRows)
            + Self.text("END \(rawValue) KB")
            + RasterJobs.receiptFooter
    }
}
#endif
