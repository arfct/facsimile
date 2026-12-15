import Foundation

#if DEBUG
/// Debug builds: strips that show whether a receipt printer stores a whole
/// fax before printing it. Each test prints its name, a pattern, and END.
/// The pattern has a black bar 8 rows tall every 250 rows, a diagonal line,
/// and a border 4 dots wide on each side, so a strip cut short or garbled
/// shows it. docs/plans/2026-12-13-fast-multi-printer.md, "Buffer test".
enum BufferTest: Int, CaseIterable, Identifiable {
    /// GS 8 L fn 112 with 64 rows: does the printer take GS 8 L at all?
    case small = 1
    /// One GS 8 L block of 2,250 rows (162,000 bytes): a typical fax, whole.
    case fax
    /// One GS 8 L block of 4,500 rows (324,000 bytes): two faxes' worth.
    case double
    /// The same 2,250 rows as 64 KB GS ( L bands (what the app sends now),
    /// to compare the stops.
    case bands

    var id: Int { rawValue }

    static let rowBytes = 72
    static let barEvery = 250

    var rows: Int {
        switch self {
        case .small: 64
        case .fax, .bands: 2_250
        case .double: 4_500
        }
    }

    var bytes: Int { rows * Self.rowBytes }

    /// Bars the strip should show.
    var bars: Int { (rows + Self.barEvery - 1) / Self.barEvery }

    var label: String {
        switch self {
        case .small: "TEST 1: GS 8 L, 64 ROWS"
        case .fax: "TEST 2: ONE BLOCK, 2,250 ROWS (162 KB)"
        case .double: "TEST 3: ONE BLOCK, 4,500 ROWS (324 KB)"
        case .bands: "TEST 4: 64 KB BANDS, 2,250 ROWS"
        }
    }

    /// The image, `rowBytes` × `rows`, 1 = black.
    static func pattern(rows: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: rows * rowBytes)
        let dots = rowBytes * 8
        for y in 0..<rows {
            let base = y * rowBytes
            if y % barEvery < 8 {
                for i in 0..<rowBytes { out[base + i] = 0xFF }
                continue
            }
            out[base] |= 0xF0
            out[base + rowBytes - 1] |= 0x0F
            let x = y % dots
            out[base + x / 8] |= 0x80 >> UInt8(x % 8)
        }
        return out
    }

    /// GS 8 L fn 112: store the whole raster in the print buffer, p 32 bits.
    static func storeLong(_ data: [UInt8], rowBytes: Int, height: Int) -> [UInt8] {
        let p = 10 + data.count
        let dots = rowBytes * 8
        return [0x1D, 0x38, 0x4C, UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF), UInt8((p >> 24) & 0xFF),
                0x30, 0x70, 0x30, 0x01, 0x01, 0x31,
                UInt8(dots & 0xFF), UInt8(dots >> 8), UInt8(height & 0xFF), UInt8(height >> 8)] + data
    }

    static func text(_ s: String) -> [UInt8] { Array(s.utf8) + [0x0A] }

    /// The whole job: reset, the name and what to expect, the strip, END,
    /// then the receipt footer (feed and cut).
    var job: [UInt8] {
        let image = Self.pattern(rows: rows)
        let body: [UInt8] = switch self {
        case .small, .fax, .double: Self.storeLong(image, rowBytes: Self.rowBytes, height: rows) + RasterJobs.printStored
        case .bands: RasterJobs.storedBands(rows: image, rowBytes: Self.rowBytes, height: rows)
        }
        return RasterJobs.receiptHeader
            + Self.text(label)
            + Self.text("\(bytes) BYTES, \(bars) BARS")
            + body
            + Self.text("END \(label.prefix(6))")
            + RasterJobs.receiptFooter
    }
}
#endif
