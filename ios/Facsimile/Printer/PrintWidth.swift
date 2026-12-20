import Foundation

/// The dots a fax prints from on a printer `dots` wide: drawn at that
/// width, never a narrower drawing scaled up, whenever the fax's source was
/// kept. A fax on the roll is drawn at the machine's width (384); a 576-dot
/// printer scaling that 1.5 times doubles every other dot, which spoils
/// dithered photos and coarsens type.
///
/// In order:
/// 1. the printer is as wide as the saved picture: the picture itself;
/// 2. drawn at this width before: that drawing, kept next to the source;
/// 3. the source kept: drawn now by the renderer at `dots`, and kept;
/// 4. otherwise (a fax saved before sources were kept, or a drawing that
///    failed): the saved picture at 384 dots, which the job scales to the
///    printer's width as before.
@MainActor
enum PrintWidth {
    /// Draws a transmission `dots` wide: `FaxRenderer` in the app, a stand-in in tests.
    typealias Render = @MainActor (_ transmission: [String: Any], _ photos: [String], _ dots: Int) async throws -> Threshold.Bitmap

    /// The app's renderer, the one that drew the fax when it came.
    static let renderer: Render = { transmission, photos, dots in
        try await FaxRenderer.shared.render(transmission: transmission, photos: photos, dots: dots).bitmap
    }

    /// The rows to print `fax` on a printer `dots` wide, or nil when its
    /// picture cannot be read.
    static func rows(for fax: SavedFax, dots: Int, store: FaxStore, render: Render = renderer) async -> PrintRows? {
        let png = store.imageURL(for: fax)
        if dots == fax.width { return PrintRows(contentsOf: png, width: dots) }
        let cache = store.printRowsURL(id: fax.id, dots: dots)
        if let drawn = read(cache, width: dots) { return drawn }
        if let source = store.source(id: fax.id) {
            do {
                let bitmap = try await render(source.transmission, source.dataURLs, dots)
                if bitmap.width == dots, bitmap.height > 0 {
                    let rows = PrintRows(bitmap: bitmap)
                    write(rows, to: cache)
                    Log.machine.info("Drew \(fax.id, privacy: .public) \(dots) dots wide to print, \(rows.height) rows")
                    return rows
                }
                Log.machine.error("Drawing \(fax.id, privacy: .public) for \(dots) dots came out \(bitmap.width) wide; scaling")
            } catch {
                Log.machine.error("Could not draw \(fax.id, privacy: .public) \(dots) dots wide: \(error.localizedDescription, privacy: .public); scaling")
            }
        }
        return PrintRows(contentsOf: png)
    }

    // MARK: Kept drawings

    /// A drawing is kept as its packed rows, deflated: `width` is in the
    /// file name, the height is what the rows come to.
    nonisolated static func encode(_ rows: PrintRows) -> Data? {
        try? (Data(rows.rows) as NSData).compressed(using: .zlib) as Data
    }

    nonisolated static func decode(_ data: Data, width: Int) -> PrintRows? {
        guard let raw = try? (data as NSData).decompressed(using: .zlib) as Data else { return nil }
        let rowBytes = (width + 7) / 8
        guard rowBytes > 0, !raw.isEmpty, raw.count % rowBytes == 0 else { return nil }
        return PrintRows(rows: [UInt8](raw), height: raw.count / rowBytes, width: width)
    }

    private static func read(_ url: URL, width: Int) -> PrintRows? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data, width: width)
    }

    private static func write(_ rows: PrintRows, to url: URL) {
        guard let data = encode(rows) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
