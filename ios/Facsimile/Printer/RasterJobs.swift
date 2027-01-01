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

    /// `encoding` picks the image's commands: GS ( L bands, GS 8 L blocks or
    /// GS v 0.
    static func receiptJob(rows: [UInt8], rowBytes: Int, height: Int, encoding: Encoding = .legacy,
                           cut: Bool = true, beep: Bool = false) -> [UInt8] {
        let body: [UInt8] = switch encoding {
        case .storedBands: storedBands(rows: rows, rowBytes: rowBytes, height: height)
        case .storedBlocks: storedBlocks(rows: rows, rowBytes: rowBytes, height: height)
        case .legacy: raster(rows: rows, rowBytes: rowBytes, height: height)
        }
        return receiptHeader + body + (cut ? receiptFooter : receiptFooterNoCut) + (beep ? Self.beep : [])
    }

    /// How a job's image is encoded, for the job log line: GS ( L stored
    /// bands (the NT-861), GS 8 L stored blocks (the TM-m30III), or GS v 0
    /// and the cat dialect.
    enum Encoding: String {
        case storedBands = "stored-bands"
        case storedBlocks = "stored-blocks"
        case legacy
    }

    /// Stored for a printer that takes it with the switch on (blocks on the
    /// TM-m30III, bands on the NT-861), GS v 0 otherwise.
    static func encoding(for profile: CatProtocol.Profile, storeBands: Bool) -> Encoding {
        guard profile.storesBands && storeBands else { return .legacy }
        return profile == .tmm30iii ? .storedBlocks : .storedBands
    }

    /// Rows in each GS 8 L block the TM-m30III stores whole before printing
    /// it. Measured 2026-12-20 on a TM-m30III (firmware 13.21 ESC/POS) over
    /// Wi-Fi at 3–10 KB/s with stalls of seconds: one block of 2048 rows ×
    /// 576 dots (147,456 bytes of data) then GS ( L fn 50 printed in one run;
    /// GS v 0 lurched. 4096 rows (294,912 bytes) was accepted but not yet
    /// seen on paper: raise this to 4096 once it is. Most faxes (about 2250
    /// rows) go as 2 blocks. Same as Android's `RasterJobs.EPSON_STORED_ROWS`.
    /// docs/plans/2026-12-18-epson-tm-m30iii.md.
    static let epsonStoredRows = 2048

    /// The most a GS 8 L block carries after its 7-byte head: 10 bytes of
    /// parameters and `epsonStoredRows` rows of 576 dots.
    static let largestStoredBlock = 10 + epsonStoredRows * 72

    /// Each block of at most `blockRows` rows stored whole with GS 8 L fn 112
    /// (as GS ( L fn 112, but a 32-bit p: `1D 38 4C p1 p2 p3 p4 30 70 30 01
    /// 01 31 xL xH yL yH d…`, p = 10 + data, little endian), then printed
    /// with GS ( L fn 50: the TM-m30III, which prints a whole fax in a run or
    /// two however slowly the bytes come.
    static func storedBlocks(rows: [UInt8], rowBytes: Int, height: Int, blockRows: Int = epsonStoredRows) -> [UInt8] {
        let dots = rowBytes * 8
        var out: [UInt8] = []
        out.reserveCapacity(rows.count + (height / blockRows + 1) * 24)
        var top = 0
        while top < height {
            let lines = min(blockRows, height - top)
            let p = UInt32(10 + rowBytes * lines)
            out += [0x1D, 0x38, 0x4C, UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF), UInt8(p >> 24),
                    0x30, 0x70, 0x30, 0x01, 0x01, 0x31,
                    UInt8(dots & 0xFF), UInt8(dots >> 8), UInt8(lines & 0xFF), UInt8(lines >> 8)]
            out += rows[(top * rowBytes)..<((top + lines) * rowBytes)]
            out += printStored
            top += lines
        }
        return out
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
    /// stall part way): zero bytes enough to fill out the largest stored
    /// image the app sends, a TM-m30III's GS 8 L block (`largestStoredBlock`,
    /// 147,466 bytes; more than the NT-861's 65,535-byte GS ( L). An image
    /// the printer was still taking is filled out with white rows, never
    /// printed, and cleared by the job's ESC @; without it the printer would
    /// read the next job as the rest of the image. A zero outside a command
    /// is NUL, which ESC/POS does nothing with. Same as Android's
    /// `RasterJobs.FINISH_CUT_SHORT`.
    static let finishCutShort = [UInt8](repeating: 0, count: max(0xFFFF, largestStoredBlock))

    /// GS ( L fn 50: print the graphic stored in the print buffer.
    static let printStored: [UInt8] = [0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32]

    /// NULs between a stored band and its print command. The printer counts a
    /// band's bytes, so when some are lost on the way it takes as many from
    /// what follows. Without these it took the 1D of `printStored`, printed
    /// the rest as `(L02`, and never printed the band (NT-861, 2026-12-24).
    /// Outside a command a NUL prints nothing. Same as Android's
    /// `RasterJobs.BAND_GUARD`.
    static let bandGuard = [UInt8](repeating: 0, count: 512)

    /// Bands of at most `bandRows` rows, each stored whole with GS ( L fn 112
    /// (`1D 28 4C pL pH 30 70 30 01 01 31 xL xH yL yH d…`, p = 10 + data,
    /// monochrome, scale 1 × 1, colour 1), then `bandGuard`, then printed with fn 50, so the
    /// motor runs through each band at full speed.
    static func storedBands(rows: [UInt8], rowBytes: Int, height: Int, bandRows: Int? = nil) -> [UInt8] {
        let band = bandRows ?? Self.bandRows(rowBytes: rowBytes)
        let dots = rowBytes * 8
        var out: [UInt8] = []
        out.reserveCapacity(rows.count + (height / band + 1) * (22 + bandGuard.count))
        var top = 0
        while top < height {
            let lines = min(band, height - top)
            let p = 10 + rowBytes * lines
            out += [0x1D, 0x28, 0x4C, UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), 0x30, 0x70, 0x30, 0x01, 0x01, 0x31,
                    UInt8(dots & 0xFF), UInt8(dots >> 8), UInt8(lines & 0xFF), UInt8(lines >> 8)]
            out += rows[(top * rowBytes)..<((top + lines) * rowBytes)]
            out += bandGuard
            out += printStored
            top += lines
        }
        return out
    }
}
