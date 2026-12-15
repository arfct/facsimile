import Foundation

/// Raster rows at another printer's width, and the ESC/POS jobs of the
/// printers that take them: the Phomemo M02 family and the NETUM NT-861.
/// See docs/plans/2026-12-13-phomemo-netum.md for the sources.
enum RasterJobs {
    /// GS v 0 blocks of at most 255 lines: the M02's firmware caps the line
    /// count at 0xFF, and the NT-861 gets the same cap to be safe.
    static let maxBlockLines = 255

    /// `rows` (`fromDots` wide, `height` high) scaled to `dots` wide, keeping
    /// aspect, nearest neighbour: output dot x takes source dot
    /// x × fromDots / dots, output row y source row y × fromDots / dots. The
    /// height is height × dots / fromDots, rounded half up.
    static func scale(rows: [UInt8], height: Int, fromDots: Int = PrintRows.dots, to dots: Int) -> (rows: [UInt8], height: Int) {
        if dots == fromDots { return (rows, height) }
        let inBytes = (fromDots + 7) / 8
        let outBytes = (dots + 7) / 8
        let outHeight = max(1, (height * dots + fromDots / 2) / fromDots)
        guard height > 0 else { return ([UInt8](repeating: 0, count: outBytes * outHeight), outHeight) }
        let sources = (0..<dots).map { $0 * fromDots / dots }
        var out = [UInt8](repeating: 0, count: outBytes * outHeight)
        for y in 0..<outHeight {
            let line = min(height - 1, y * fromDots / dots) * inBytes
            for (x, sx) in sources.enumerated() where rows[line + sx / 8] & (0x80 >> UInt8(sx % 8)) != 0 {
                out[y * outBytes + x / 8] |= 0x80 >> UInt8(x % 8)
            }
        }
        return (out, outHeight)
    }

    /// `rows` (`rowBytes` a row, `height` rows, `dots` dots of each row used)
    /// turned 180°: the last row first, each row right to left, so the fax
    /// comes out bottom first. Dot (x, y) moves to (dots − 1 − x,
    /// height − 1 − y); padding bits past `dots` stay white.
    static func rotate180(rows: [UInt8], rowBytes: Int, height: Int, dots: Int? = nil) -> [UInt8] {
        let used = dots ?? rowBytes * 8
        let n = rowBytes * height
        var out = [UInt8](repeating: 0, count: n)
        if used == rowBytes * 8 {
            for i in 0..<n { out[n - 1 - i] = Self.reversed[Int(rows[i])] }
            return out
        }
        for y in 0..<height {
            let from = y * rowBytes
            let to = (height - 1 - y) * rowBytes
            for x in 0..<used where rows[from + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                let tx = used - 1 - x
                out[to + tx / 8] |= 0x80 >> UInt8(tx % 8)
            }
        }
        return out
    }

    /// Each byte with its bits in the other order.
    private static let reversed: [UInt8] = (0..<256).map { b in
        var r: UInt8 = 0
        for i in 0..<8 where b & (1 << i) != 0 { r |= 0x80 >> UInt8(i) }
        return r
    }

    /// GS v 0 blocks for whole rows `rowBytes` wide.
    static func raster(rows: [UInt8], rowBytes: Int, height: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(rows.count + (height / maxBlockLines + 1) * 8)
        var top = 0
        while top < height {
            let lines = min(maxBlockLines, height - top)
            out += EscPos.rasterPrefix
            out += [UInt8(rowBytes & 0xFF), UInt8(rowBytes >> 8), UInt8(lines & 0xFF), UInt8(lines >> 8)]
            out += rows[(top * rowBytes)..<((top + lines) * rowBytes)]
            top += lines
        }
        return out
    }

    /// The Phomemo M02 header (vivier/phomemo-tools): reset, centre, and
    /// Phomemo's `1F 11 02 04`.
    static let phomemoHeader: [UInt8] = [0x1B, 0x40, 0x1B, 0x61, 0x01, 0x1F, 0x11, 0x02, 0x04]
    /// Its footer: print and feed 2 lines twice, then the four status
    /// queries the Phomemo app ends with.
    static let phomemoFooter: [UInt8] = [0x1B, 0x64, 0x02, 0x1B, 0x64, 0x02,
                                         0x1F, 0x11, 0x08, 0x1F, 0x11, 0x0E, 0x1F, 0x11, 0x07, 0x1F, 0x11, 0x09]

    static func phomemoJob(rows: [UInt8], rowBytes: Int, height: Int) -> [UInt8] {
        phomemoHeader + raster(rows: rows, rowBytes: rowBytes, height: height) + phomemoFooter
    }

    /// Generic ESC/POS for a receipt printer with a cutter (the NT-861):
    /// reset, the rows, feed 3 lines, then feed to the cutter and half cut.
    static let receiptHeader: [UInt8] = [0x1B, 0x40]
    static let receiptFooter: [UInt8] = [0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00]
    /// With CUT off: feed 7 lines, past the tear bar, and no cut.
    static let receiptFooterNoCut: [UInt8] = [0x1B, 0x64, 0x07]
    /// ESC B n t: two beeps of 200 ms. Not Epson's: the buzzer command of
    /// Chinese ESC/POS firmware such as the NT-861's ZYWELL.
    static let beep: [UInt8] = [0x1B, 0x42, 0x02, 0x02]

    static func receiptJob(rows: [UInt8], rowBytes: Int, height: Int, storeBands: Bool = false,
                           cut: Bool = true, beep: Bool = false) -> [UInt8] {
        receiptHeader
            + (storeBands ? storedBands(rows: rows, rowBytes: rowBytes, height: height) : raster(rows: rows, rowBytes: rowBytes, height: height))
            + (cut ? receiptFooter : receiptFooterNoCut)
            + (beep ? Self.beep : [])
    }

    /// How a job's image is encoded, for the job log line.
    enum Encoding: String {
        case storedBands = "stored-bands"
        case legacy
    }

    static func encoding(for profile: CatProtocol.Profile, storeBands: Bool) -> Encoding {
        profile.storesBands && storeBands ? .storedBands : .legacy
    }

    /// The most image data stored in the printer before each print command:
    /// the most one GS ( L carries (p ≤ 65,535, 10 of it parameters), so a
    /// fax prints in as few runs as the command allows. 16 KB lurched over
    /// Bluetooth on the NT-861. docs/plans/2026-12-13-fast-multi-printer.md.
    static let storedBandBytes = 65_520

    /// Rows a band: the most whole multiples of 8 rows whose data fits
    /// `bufferBytes`, at least 8. 576 dots: 904 rows (65,088 bytes).
    static func bandRows(rowBytes: Int, bufferBytes: Int = storedBandBytes) -> Int {
        max(8, bufferBytes / max(1, rowBytes) / 8 * 8)
    }

    /// Sent first after an ESC/POS job was cut short (a disconnect or a
    /// stall part way): 65,535 zero bytes, the most one GS ( L carries. A
    /// band the printer was still taking is filled out with white rows, never
    /// printed, and cleared by the job's ESC @; without it the printer would
    /// read the next job as the rest of the band. A zero outside a command is
    /// NUL, which ESC/POS does nothing with.
    static let finishCutShort = [UInt8](repeating: 0, count: 65_535)

    /// GS ( L fn 50: print the graphic stored in the print buffer.
    static let printStored: [UInt8] = [0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32]

    /// Bands of at most `bandRows` rows, each stored whole with GS ( L fn 112
    /// (`1D 28 4C pL pH 30 70 30 01 01 31 xL xH yL yH d…`, p = 10 + data,
    /// monochrome, scale 1 × 1, colour 1), then printed with fn 50, so the
    /// motor runs through each band at full speed.
    static func storedBands(rows: [UInt8], rowBytes: Int, height: Int, bandRows: Int? = nil) -> [UInt8] {
        let band = bandRows ?? Self.bandRows(rowBytes: rowBytes)
        let dots = rowBytes * 8
        var out: [UInt8] = []
        out.reserveCapacity(rows.count + (height / band + 1) * 22)
        var top = 0
        while top < height {
            let lines = min(band, height - top)
            let p = 10 + rowBytes * lines
            out += [0x1D, 0x28, 0x4C, UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), 0x30, 0x70, 0x30, 0x01, 0x01, 0x31,
                    UInt8(dots & 0xFF), UInt8(dots >> 8), UInt8(lines & 0xFF), UInt8(lines >> 8)]
            out += rows[(top * rowBytes)..<((top + lines) * rowBytes)]
            out += printStored
            top += lines
        }
        return out
    }
}
