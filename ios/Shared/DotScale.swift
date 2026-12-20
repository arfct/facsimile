import CoreGraphics

/// Whole device pixels per printer dot, so a 1-bit bitmap drawn with no
/// smoothing stays hard: every dot is k by k device pixels, k a whole
/// number, the largest that fits, and the bitmap starts on a whole device
/// pixel. The roll, the FAX sheet's pages and photos and the photo preview
/// are drawn this way; the widget's medium and large sizes take k from here.
enum DotScale {
    /// How a bitmap is drawn in the room it has.
    struct Fit: Equatable, Sendable {
        /// Device pixels a dot, each way; 0 when not even one a pixel fits
        /// and the bitmap is scaled down to fit instead.
        var pixels: Int
        /// Points a dot.
        var points: CGFloat

        var isWhole: Bool { pixels > 0 }
    }

    /// The whole device pixels in `points`. A length a rounding error short
    /// of a whole pixel (1109.9999 for 370 pt at 3x) counts as that pixel.
    static func pixels(in points: CGFloat, displayScale: CGFloat) -> Int {
        guard points > 0, displayScale > 0, points.isFinite else { return 0 }
        return Int((points * displayScale + 1e-6).rounded(.down))
    }

    /// `dots` across in `width` points, and `rows` down in `height` points
    /// when both are given: k = the whole device pixels of the room over the
    /// dots (and over the rows), at least 1. When not even 1 fits, the
    /// bitmap is scaled to fit the room (`Fit.pixels` 0).
    static func fit(dots: Int, rows: Int = 0, width: CGFloat, height: CGFloat = .infinity,
                    displayScale: CGFloat) -> Fit {
        guard dots > 0, width > 0, displayScale > 0 else { return Fit(pixels: 0, points: 0) }
        let tall = rows > 0 && height.isFinite
        var k = pixels(in: width, displayScale: displayScale) / dots
        if tall { k = min(k, pixels(in: height, displayScale: displayScale) / rows) }
        if k >= 1 { return Fit(pixels: k, points: CGFloat(k) / displayScale) }
        var points = width / CGFloat(dots)
        if tall { points = min(points, max(0, height) / CGFloat(rows)) }
        return Fit(pixels: 0, points: points)
    }

    /// The largest whole number of device pixels per dot with `dots` fitting
    /// in `width` points, as points per dot; nil when not even one fits.
    static func pointsPerDot(width: CGFloat, dots: Int, displayScale: CGFloat) -> CGFloat? {
        let fit = fit(dots: dots, width: width, displayScale: displayScale)
        return fit.isWhole ? fit.points : nil
    }

    /// The leading inset that centres `content` points in `container`
    /// points, rounded down to a whole device pixel, so the content starts
    /// on one. Never negative.
    static func inset(centring content: CGFloat, in container: CGFloat, displayScale: CGFloat) -> CGFloat {
        let room = max(0, container - content) / 2
        guard displayScale > 0 else { return room }
        return CGFloat(pixels(in: room, displayScale: displayScale)) / displayScale
    }
}
