import CoreGraphics
import Foundation
import ImageIO

/// A sticker that can be put on a fax: a black and white picture with a clear
/// ground, from `stickers/` at the root of the repo.
struct Sticker: Identifiable, Equatable, Sendable {
    let id: String
    /// In capitals, as it is read out.
    let name: String
    /// How wide it is put on, in sheet widths.
    let width: CGFloat
    let image: CGImage

    /// Its height over its width.
    var ratio: CGFloat { CGFloat(image.height) / CGFloat(max(1, image.width)) }

    static func == (a: Sticker, b: Sticker) -> Bool { a.id == b.id }

    /// The bundled ones, in the order shown, read once.
    static let all = list(in: folder(in: Bundle.main.url(forResource: "stickers", withExtension: nil)))

    /// The private ones `scripts/fetch-stickers.sh` adds, in place of
    /// `stickers/`'s own when they are there.
    static func folder(in stickers: URL?) -> URL? {
        guard let fetched = stickers?.appendingPathComponent("magiccap", isDirectory: true),
              FileManager.default.fileExists(atPath: fetched.appendingPathComponent("stickers.json").path) else { return stickers }
        return fetched
    }

    /// Those `stickers.json` in `folder` lists; one whose picture cannot be
    /// read is left out.
    static func list(in folder: URL?) -> [Sticker] {
        struct Listed: Decodable {
            struct Entry: Decodable {
                var id: String
                var name: String
                var file: String
                var width: Double
            }
            var stickers: [Entry]
        }
        guard let folder else {
            Log.share.error("No stickers folder in the bundle")
            return []
        }
        do {
            let listed = try JSONDecoder().decode(Listed.self, from: Data(contentsOf: folder.appendingPathComponent("stickers.json")))
            return listed.stickers.compactMap { entry in
                let url = folder.appendingPathComponent(entry.file)
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    Log.share.error("Sticker \(entry.id, privacy: .public) not read")
                    return nil
                }
                return Sticker(id: entry.id, name: entry.name, width: entry.width, image: image)
            }
        } catch {
            Log.share.error("Stickers not read: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}
