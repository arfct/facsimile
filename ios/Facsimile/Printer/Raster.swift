import CoreGraphics
import Foundation
import ImageIO

/// A fax as the printer takes it: 384 dots a row, 48 bytes a row, the
/// leftmost dot in the high bit, 1 for black.
struct PrintRows: Equatable, Sendable {
    static let dots = 384
    static let rowBytes = dots / 8

    var rows: [UInt8]
    var height: Int

    /// Packs a grey bitmap already `dots` wide: dark pixels (below 128) are black.
    init(bitmap: Threshold.Bitmap) {
        precondition(bitmap.width == Self.dots)
        var rows = [UInt8](repeating: 0, count: Self.rowBytes * bitmap.height)
        for y in 0..<bitmap.height {
            let line = y * bitmap.width
            for x in 0..<bitmap.width where bitmap.pixels[line + x] < 128 {
                rows[y * Self.rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
            }
        }
        self.rows = rows
        self.height = bitmap.height
    }

    init(rows: [UInt8], height: Int) {
        self.rows = rows
        self.height = height
    }

    /// Any image, scaled to 384 dots wide and cut to black and white the way
    /// the app's own faxes are. A saved fax is 384 wide already and passes
    /// through unchanged.
    init?(image: CGImage) {
        guard image.width > 0 else { return nil }
        let height = max(1, Int((Double(image.height) * Double(Self.dots) / Double(image.width)).rounded()))
        guard let bitmap = Threshold.bitmap(from: image, width: Self.dots, height: height) else { return nil }
        self.init(bitmap: bitmap)
    }

    init?(png: Data) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image: image)
    }

    init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        self.init(png: data)
    }

    /// The rows as a 0/255 bitmap, for tests and previews.
    var bitmap: Threshold.Bitmap {
        var pixels = [UInt8](repeating: 255, count: Self.dots * height)
        for y in 0..<height {
            for x in 0..<Self.dots where rows[y * Self.rowBytes + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                pixels[y * Self.dots + x] = 0
            }
        }
        return Threshold.Bitmap(width: Self.dots, height: height, pixels: pixels)
    }

    /// The whole cat-dialect job, with the reference's normal darkness and
    /// 96 dots (12 mm) of blank paper after, enough to clear the tear bar.
    func catJob() -> [UInt8] {
        // The rows are always whole, so this cannot throw.
        (try? CatProtocol.buildJob(rows: rows, height: height, darkness: .normal, feedDots: 96)) ?? []
    }

    /// The whole ESC/POS job, with the reference's normal darkness and its
    /// four line feeds after, as the Android app sends it.
    func escPosJob() -> [UInt8] {
        // The rows are always whole, so this cannot throw.
        (try? EscPos.buildJob(rows: rows, height: height)) ?? []
    }

    /// The whole cat-dialect job for a printer profile, each with 96 dots of
    /// paper after. Profiles that speak only ESC/POS get the CTP500's.
    func job(for profile: CatProtocol.Profile) -> [UInt8] {
        switch profile {
        case .p1: (try? CatProtocol.buildP1Job(rows: rows, height: height, feedDots: 96)) ?? []
        default: catJob()
        }
    }

    /// The fax turned 180°, so it prints bottom first.
    func rotated() -> PrintRows {
        PrintRows(rows: RasterJobs.rotate180(rows: rows, rowBytes: Self.rowBytes, height: height, dots: Self.dots), height: height)
    }

    /// The rows scaled to `dots` wide, keeping aspect.
    func scaled(to dots: Int) -> (rows: [UInt8], height: Int) {
        RasterJobs.scale(rows: rows, height: height, to: dots)
    }

    /// The whole ESC/POS job for a printer profile: the CTP500's for the
    /// CTP500 and the P1, Phomemo's for the M02 family, generic ESC/POS with
    /// a cut for the NT-861 and the TM-m30III (which never beeps), the rows
    /// scaled to the printer's width. With
    /// `rotate` the image is turned 180° after scaling, before encoding (the
    /// whole image, then any bands). `cut` and `beep` end a receipt
    /// printer's job; other models ignore them.
    func escPosJob(for profile: CatProtocol.Profile, storeBands: Bool = false, rotate: Bool = false,
                   cut: Bool = true, beep: Bool = false) -> [UInt8] {
        let (wide, height) = scaled(to: profile.dots)
        let rowBytes = (profile.dots + 7) / 8
        let rows = rotate ? RasterJobs.rotate180(rows: wide, rowBytes: rowBytes, height: height, dots: profile.dots) : wide
        switch profile {
        case .ctp500, .p1: return rotate ? rotated().escPosJob() : escPosJob()
        case .m02, .m02s, .m02pro: return RasterJobs.phomemoJob(rows: rows, rowBytes: rowBytes, height: height)
        case .nt861: return RasterJobs.receiptJob(rows: rows, rowBytes: rowBytes, height: height, storeBands: storeBands, cut: cut, beep: beep)
        case .tmm30iii: return RasterJobs.receiptJob(rows: rows, rowBytes: rowBytes, height: height, storeBands: storeBands, cut: cut)
        case .escpos80: return RasterJobs.receiptJob(rows: rows, rowBytes: rowBytes, height: height, cut: cut, beep: beep)
        }
    }
}
