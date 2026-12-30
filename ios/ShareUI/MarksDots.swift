import CoreGraphics
import Foundation

/// Marks as they print on a sheet `across` dots wide, for the sheet being
/// written. Each dot is taken from the `MarksLayer` pixels under it by the
/// renderer's own rule (`drawLayer` in `server/public/render/render.js`): at
/// least half covered, black or white, a sticker's grays dithered with Bayer's
/// 2x2 matrix on the sheet's dots.
struct MarksDots {
    let left: Int
    let top: Int
    let width: Int
    let height: Int
    /// A gray and an alpha a dot: black or white, solid or clear.
    let pixels: [UInt8]

    /// The strokes in one picture; nil when none is on the sheet.
    init?(strokes: [Marks.Stroke], across: Int) {
        guard let first = strokes.first else { return nil }
        let bounds = strokes.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
            .intersection(CGRect(x: 0, y: 0, width: 1, height: Marks.maxHeight))
        guard !bounds.isEmpty else { return nil }
        let scale = CGFloat(MarksLayer.width)
        self.init(stickers: [], paths: strokes.map { ($0.bounds, Marks.Stroke.path($0.points, scale: scale)) }, bounds: bounds, across: across)
    }

    /// One sticker, its parts off the sheet's sides too.
    init?(_ placed: Marks.Placed, across: Int) {
        self.init(stickers: [placed], paths: [], bounds: placed.bounds, across: across)
    }

    private init?(stickers: [Marks.Placed], paths: [(CGRect, CGPath)], bounds: CGRect, across: Int) {
        let k = MarksLayer.width / across, scale = CGFloat(across)
        let left = Int((bounds.minX * scale).rounded(.down)), top = Int((bounds.minY * scale).rounded(.down))
        let width = max(1, Int((bounds.maxX * scale).rounded(.up)) - left)
        let height = max(1, Int((bounds.maxY * scale).rounded(.up)) - top)
        guard let layer = try? MarksLayer.band(stickers, paths: paths, left: left * k, top: top * k, width: width * k, height: height * k)
        else { return nil }
        let matrix = [0, 2, 3, 1]
        var out = [UInt8](repeating: 0, count: width * height * 2)
        layer.withUnsafeBufferPointer { layer in
            let row = width * k * 4
            for y in 0..<height {
                for x in 0..<width {
                    let from = y * k * row + x * k * 4
                    var covered = 0, sum = 0
                    for v in 0..<k {
                        for u in 0..<k {
                            let p = from + v * row + u * 4
                            guard layer[p + 3] >= 128 else { continue }
                            covered += 1
                            sum += Int(layer[p])
                        }
                    }
                    guard covered * 2 >= k * k else { continue }
                    let middle = from + k / 2 * row + k / 2 * 4
                    let gray = Int(layer[middle])
                    let ink: Bool
                    if layer[middle + 3] >= 128, gray >= 43, gray < 213 {
                        // The layer's own two grays.
                        let level = matrix[((top + y) & 1) * 2 + ((left + x) & 1)]
                        ink = (gray < 128 ? 85 : 170) * 8 < (2 * level + 1) * 255
                    } else {
                        ink = sum < 128 * covered
                    }
                    let o = (y * width + x) * 2
                    out[o] = ink ? 0 : 255
                    out[o + 1] = 255
                }
            }
        }
        (self.left, self.top, self.width, self.height, pixels) = (left, top, width, height, out)
    }

    var image: CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 16, bytesPerRow: width * 2,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Where it goes on paper with `scale` points a dot.
    func frame(scale: CGFloat) -> CGRect {
        CGRect(x: CGFloat(left) * scale, y: CGFloat(top) * scale, width: CGFloat(width) * scale, height: CGFloat(height) * scale)
    }
}
