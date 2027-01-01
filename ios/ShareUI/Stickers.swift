import CoreGraphics
import Foundation
import ImageIO

/// A sticker that can be put on a fax: a grayscale picture with a clear
/// ground, from a pack in `stickers/` at the root of the repo.
struct Sticker: Identifiable, Equatable, Sendable {
    let id: String
    /// In capitals, as it is read out.
    let name: String
    /// How wide it is put on, in sheet widths.
    let width: CGFloat
    /// Its height over its width.
    let ratio: CGFloat
    private let picture: Picture

    /// Read and reduced the first time, which takes some milliseconds.
    var image: CGImage { picture.image }

    /// A picture's pixels for the sheet's whole width.
    static let sheetPixels: CGFloat = 3072

    init(id: String, name: String, width: CGFloat, image: CGImage) {
        (self.id, self.name, self.width) = (id, name, width)
        ratio = CGFloat(image.height) / CGFloat(max(1, image.width))
        picture = Picture(image)
    }

    /// One whose picture is read when it is first shown. `hint` is its size in
    /// pixels as the pack gives it; without one the file is opened for it, and
    /// nil is for a file that is no picture.
    private init?(id: String, name: String, hint: (width: Int, height: Int)?, url: URL) {
        guard let (width, height) = hint ?? Self.size(of: url), width > 0, height > 0 else { return nil }
        (self.id, self.name) = (id, name)
        self.width = CGFloat(width) / Self.sheetPixels
        ratio = CGFloat(height) / CGFloat(width)
        picture = Picture(url)
    }

    /// A picture's size in pixels, from its file.
    static func size(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    static func == (a: Sticker, b: Sticker) -> Bool { a.id == b.id }

    /// The bundled ones, in the order shown, listed once.
    static let all = list(in: pack(in: Bundle.main.url(forResource: "stickers", withExtension: nil)))

    /// The private pack `scripts/fetch-stickers.sh` adds, in place of the
    /// public one when it is there.
    static func pack(in stickers: URL?) -> URL? {
        guard let stickers else { return nil }
        let fetched = stickers.appendingPathComponent("magiccap", isDirectory: true)
        if FileManager.default.fileExists(atPath: fetched.appendingPathComponent("Contents.json").path) { return fetched }
        return stickers.appendingPathComponent("facsimile", isDirectory: true)
    }

    /// Those in `pack`, laid out as Xcode's `.stickerpack` for Messages is.
    /// Its folder isn't named so: App Store Connect refuses the app if it is.
    /// One whose picture cannot be read is left out.
    static func list(in pack: URL?) -> [Sticker] {
        struct Pack: Decodable {
            struct Entry: Decodable { var filename: String }
            var stickers: [Entry]
        }
        struct Contents: Decodable {
            struct Properties: Decodable {
                var filename: String
                var label: String?
                /// The picture's size in pixels. Ours: Xcode and Messages pass over them.
                var width, height: Int?
                var size: (width: Int, height: Int)? {
                    guard let width, let height, width > 0, height > 0 else { return nil }
                    return (width, height)
                }
                enum CodingKeys: String, CodingKey { case filename, width, height, label = "accessibility-label" }
            }
            var properties: Properties
        }
        func read<T: Decodable>(_ type: T.Type, in folder: URL) throws -> T {
            try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent("Contents.json")))
        }
        guard let pack else {
            Log.share.error("No stickers folder in the bundle")
            return []
        }
        do {
            return try read(Pack.self, in: pack).stickers.compactMap { entry in
                let folder = pack.appendingPathComponent(entry.filename, isDirectory: true)
                let id = folder.deletingPathExtension().lastPathComponent
                guard let contents = try? read(Contents.self, in: folder),
                      let sticker = Sticker(id: id, name: (contents.properties.label ?? id).uppercased(),
                                            hint: contents.properties.size,
                                            url: folder.appendingPathComponent(contents.properties.filename)) else {
                    Log.share.error("Sticker \(id, privacy: .public) not read")
                    return nil
                }
                return sticker
            }
        } catch {
            Log.share.error("Stickers not read: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// `image` with each block of pixels that are all one made one pixel: a
    /// pack for Messages has its pixel art blown up.
    static func reduced(_ image: CGImage) -> CGImage {
        let width = image.width, height = image.height
        func context(_ width: Int, _ height: Int) -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let large = context(width, height) else { return image }
        large.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let from = large.data?.assumingMemoryBound(to: UInt32.self) else { return image }
        func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }
        // The pixels change only at multiples of the block's side.
        var side = divisor(width, height)
        for y in 0..<height where side > 1 {
            let row = from + y * width
            if y > 0 {
                if memcmp(row, row - width, width * 4) == 0 { continue }
                side = divisor(side, y)
            }
            for x in 1..<width where row[x] != row[x - 1] { side = divisor(side, x) }
        }
        guard side > 1, let small = context(width / side, height / side),
              let to = small.data?.assumingMemoryBound(to: UInt32.self) else { return image }
        for y in 0..<height / side {
            for x in 0..<width / side { to[y * (width / side) + x] = from[y * side * width + x * side] }
        }
        return small.makeImage() ?? image
    }

    /// A picture, read from its file once.
    private final class Picture: @unchecked Sendable {
        /// One at a time: a picture is megabytes before it is reduced, and the
        /// share extension has little memory.
        private static let lock = NSLock()
        private let url: URL?
        private var read: CGImage?

        init(_ image: CGImage) { (url, read) = (nil, image) }
        init(_ url: URL) { self.url = url }

        var image: CGImage {
            Self.lock.withLock {
                if let read { return read }
                // An animated one is its first frame, as paper has.
                let source = url.flatMap { CGImageSourceCreateWithURL($0 as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) }
                let image = autoreleasepool { source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map(Sticker.reduced) } ?? Self.none
                read = image
                return image
            }
        }

        /// One clear pixel.
        private static let none = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
}
