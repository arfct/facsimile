import CoreGraphics

/// How one attached photo is cropped (docs/plans/2026-12-19-photo-crop.md):
/// a ratio and a rectangle in the source photo, in fractions of its width and
/// height. The rectangle has the ratio's shape in pixels and lies inside the
/// photo. The crop is cut on the phone before the photo is sent, so nothing
/// here goes in the payload.
///
/// The math needs only the source's aspect (width over height); the pixel
/// size never matters, so a photo decoded at any size crops the same.
struct PhotoCrop: Hashable, Sendable {
    /// In the order the crop screen offers them; the first is a new photo's.
    enum Ratio: String, CaseIterable, Identifiable, Hashable, Sendable {
        case original
        case square = "1:1"
        case landscape = "4:3"
        case portrait = "3:4"
        case wide = "16:9"
        case tall = "9:16"

        var id: String { rawValue }

        /// The name the crop screen shows.
        var displayName: String { self == .original ? "ORIGINAL" : rawValue }

        /// Width over height in pixels, for a source of aspect `source`.
        func aspect(source: Double) -> Double {
            switch self {
            case .original: source
            case .square: 1
            case .landscape: 4.0 / 3.0
            case .portrait: 3.0 / 4.0
            case .wide: 16.0 / 9.0
            case .tall: 9.0 / 16.0
            }
        }
    }

    static let minZoom = 1.0
    static let maxZoom = 3.0

    var ratio: Ratio = .original
    /// The rectangle, in fractions of the source's width and height.
    var x = 0.0
    var y = 0.0
    var width = 1.0
    var height = 1.0

    /// ORIGINAL at zoom 1: the whole photo.
    static let none = PhotoCrop()

    var isNone: Bool { self == .none }

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }

    /// The largest rectangle of `ratio` that fits a source of aspect
    /// `source`, in fractions of its sides: zoom 1's size.
    static func fullSize(_ ratio: Ratio, source: Double) -> CGSize {
        let a = max(source, .leastNonzeroMagnitude)
        let r = ratio.aspect(source: a)
        // A rectangle w × h in fractions is (w·W) × (h·H) pixels, so its
        // pixel aspect is (w / h) · a.
        return r >= a ? CGSize(width: 1, height: a / r) : CGSize(width: r / a, height: 1)
    }

    /// The crop of `ratio` at `zoom` (clamped to 1…3) around `center`,
    /// moved as little as needed to lie inside the photo.
    static func make(_ ratio: Ratio, zoom: Double, center: CGPoint, source: Double) -> PhotoCrop {
        let z = min(max(zoom, minZoom), maxZoom)
        let full = fullSize(ratio, source: source)
        let w = full.width / z, h = full.height / z
        let cx = min(max(center.x, w / 2), 1 - w / 2)
        let cy = min(max(center.y, h / 2), 1 - h / 2)
        return PhotoCrop(ratio: ratio, x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    /// 1 for the largest rectangle of the ratio, up to 3.
    func zoom(source: Double) -> Double {
        let full = Self.fullSize(ratio, source: source)
        return max(full.width / max(width, .leastNonzeroMagnitude), full.height / max(height, .leastNonzeroMagnitude))
    }

    /// Another ratio, keeping the centre and the zoom, pulled back inside.
    func with(_ ratio: Ratio, source: Double) -> PhotoCrop {
        Self.make(ratio, zoom: zoom(source: source), center: center, source: source)
    }

    /// Zoomed to `zoom` about the same centre, kept inside.
    func zoomed(to zoom: Double, source: Double) -> PhotoCrop {
        Self.make(ratio, zoom: zoom, center: center, source: source)
    }

    /// The rectangle moved by fractions of the photo's sides, kept inside.
    func moved(by dx: Double, _ dy: Double, source: Double) -> PhotoCrop {
        Self.make(ratio, zoom: zoom(source: source), center: CGPoint(x: center.x + dx, y: center.y + dy), source: source)
    }

    /// The rectangle in a source of `size` (points or pixels).
    func rect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
    }
}
