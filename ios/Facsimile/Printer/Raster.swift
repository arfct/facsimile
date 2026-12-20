import CoreGraphics
import Foundation
import ImageIO

/// A fax as the printer takes it: `width` dots a row (384 unless drawn for a
/// wider printer, `PrintWidth`), the row padded to whole bytes, the leftmost
/// dot in the high bit, 1 for black.
struct PrintRows: Equatable, Sendable {
    /// The width of the cat-dialect printers and of a fax on the roll.
    static let dots = 384
    static let rowBytes = dots / 8

    var rows: [UInt8]
    var height: Int
    /// Dots a row.
    var width: Int = Self.dots

    var rowBytes: Int { (width + 7) / 8 }

    /// Packs a grey bitmap, one dot a pixel, as wide as the bitmap: dark
    /// pixels (below 128) are black.
    init(bitmap: Threshold.Bitmap) {
        let rowBytes = (bitmap.width + 7) / 8
        var rows = [UInt8](repeating: 0, count: rowBytes * bitmap.height)
        for y in 0..<bitmap.height {
            let line = y * bitmap.width
            for x in 0..<bitmap.width where bitmap.pixels[line + x] < 128 {
                rows[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
            }
        }
        self.rows = rows
        self.height = bitmap.height
        self.width = bitmap.width
    }

    init(rows: [UInt8], height: Int, width: Int = Self.dots) {
        self.rows = rows
        self.height = height
        self.width = width
    }

    /// Any image, scaled to `width` dots wide (384 unless asked) and cut to
    /// black and white the way the app's own faxes are. A saved fax as wide
    /// already passes through unchanged.
    init?(image: CGImage, width: Int = Self.dots) {
        guard image.width > 0, width > 0 else { return nil }
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        guard let bitmap = Threshold.bitmap(from: image, width: width, height: height) else { return nil }
        self.init(bitmap: bitmap)
    }

    init?(png: Data, width: Int = Self.dots) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image: image, width: width)
    }

    init?(contentsOf url: URL, width: Int = Self.dots) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        self.init(png: data, width: width)
    }

    /// The rows as a 0/255 bitmap, for tests and previews.
    var bitmap: Threshold.Bitmap {
        var pixels = [UInt8](repeating: 255, count: width * height)
        for y in 0..<height {
            for x in 0..<width where rows[y * rowBytes + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                pixels[y * width + x] = 0
            }
        }
        return Threshold.Bitmap(width: width, height: height, pixels: pixels)
    }

    /// The rows 384 dots wide, for the printers that take only that: these,
    /// or these scaled when drawn for a wider printer.
    var narrow: PrintRows {
        if width == Self.dots { return self }
        let (rows, height) = scaled(to: Self.dots)
        return PrintRows(rows: rows, height: height)
    }

    /// The whole cat-dialect job, with the reference's normal darkness and
    /// 96 dots (12 mm) of blank paper after, enough to clear the tear bar.
    func catJob() -> [UInt8] {
        let rows = narrow
        // The rows are always whole, so this cannot throw.
        return (try? CatProtocol.buildJob(rows: rows.rows, height: rows.height, darkness: .normal, feedDots: 96)) ?? []
    }

    /// The whole ESC/POS job, with the reference's normal darkness and its
    /// four line feeds after, as the Android app sends it.
    func escPosJob() -> [UInt8] {
        let rows = narrow
        // The rows are always whole, so this cannot throw.
        return (try? EscPos.buildJob(rows: rows.rows, height: rows.height)) ?? []
    }

    /// The whole cat-dialect job for a printer profile, each with 96 dots of
    /// paper after. Profiles that speak only ESC/POS get the CTP500's.
    func job(for profile: CatProtocol.Profile) -> [UInt8] {
        switch profile {
        case .p1:
            let rows = narrow
            return (try? CatProtocol.buildP1Job(rows: rows.rows, height: rows.height, feedDots: 96)) ?? []
        default: return catJob()
        }
    }

    /// The fax turned 180°, so it prints bottom first.
    func rotated() -> PrintRows {
        PrintRows(rows: RasterJobs.rotate180(rows: rows, rowBytes: rowBytes, height: height, dots: width), height: height, width: width)
    }

    /// The rows scaled to `dots` wide, keeping aspect; as they are when
    /// already that wide.
    func scaled(to dots: Int) -> (rows: [UInt8], height: Int) {
        RasterJobs.scale(rows: rows, height: height, fromDots: width, to: dots)
    }

    /// The whole ESC/POS job for a printer profile: the CTP500's for the
    /// CTP500 and the P1, Phomemo's for the M02 family, generic ESC/POS with
    /// a cut for the NT-861 and the TM-m30III (which never beeps; with
    /// `storeBands`, GS ( L bands on the NT-861, GS 8 L blocks on the
    /// TM-m30III), the rows
    /// scaled to the printer's width unless drawn at it (`PrintWidth`). With
    /// `rotate` the image is turned 180° after scaling, before encoding (the
    /// whole image, then any bands). `cut` and `beep` end a receipt
    /// printer's job; other models ignore them.
    func escPosJob(for profile: CatProtocol.Profile, storeBands: Bool = false, rotate: Bool = false,
                   cut: Bool = true, beep: Bool = false) -> [UInt8] {
        let (wide, height) = scaled(to: profile.dots)
        let rowBytes = (profile.dots + 7) / 8
        let rows = rotate ? RasterJobs.rotate180(rows: wide, rowBytes: rowBytes, height: height, dots: profile.dots) : wide
        switch profile {
        case .ctp500, .p1: return rotate ? narrow.rotated().escPosJob() : escPosJob()
        case .m02, .m02s, .m02pro: return RasterJobs.phomemoJob(rows: rows, rowBytes: rowBytes, height: height)
        case .nt861, .tmm30iii:
            let encoding = RasterJobs.encoding(for: profile, storeBands: storeBands)
            return RasterJobs.receiptJob(rows: rows, rowBytes: rowBytes, height: height, encoding: encoding, cut: cut, beep: beep && profile.beeps)
        case .escpos80: return RasterJobs.receiptJob(rows: rows, rowBytes: rowBytes, height: height, cut: cut, beep: beep)
        }
    }
}
