import CoreGraphics

/// The size a dot bitmap is drawn at. It fills the width it has, a whole
/// number of device pixels wide, and is smoothed: a dot is seldom a whole
/// number of pixels. The roll, the FAX sheet's pages and photos and the
/// photo preview are drawn this way.
enum DotScale {
    /// The whole device pixels in `points`. A length a rounding error short
    /// of a whole pixel (1109.9999 for 370 pt at 3x) counts as that pixel.
    static func pixels(in points: CGFloat, displayScale: CGFloat) -> Int {
        guard points > 0, displayScale > 0, points.isFinite else { return 0 }
        return Int((points * displayScale + 1e-6).rounded(.down))
    }

    /// `points` rounded down to whole device pixels.
    static func whole(_ points: CGFloat, displayScale: CGFloat) -> CGFloat {
        guard displayScale > 0 else { return max(0, points) }
        return CGFloat(pixels(in: points, displayScale: displayScale)) / displayScale
    }

    /// Points a dot, for `dots` across `width` points, and `rows` down
    /// `height` points when both are given.
    static func points(dots: Int, rows: Int = 0, width: CGFloat, height: CGFloat = .infinity,
                       displayScale: CGFloat) -> CGFloat {
        guard dots > 0 else { return 0 }
        let across = whole(width, displayScale: displayScale) / CGFloat(dots)
        guard rows > 0, height.isFinite else { return across }
        return min(across, whole(height, displayScale: displayScale) / CGFloat(rows))
    }

    /// The leading inset that centres `content` points in `container`
    /// points, rounded down to a whole device pixel, so the content starts
    /// on one. Never negative.
    static func inset(centring content: CGFloat, in container: CGFloat, displayScale: CGFloat) -> CGFloat {
        whole(max(0, container - content) / 2, displayScale: displayScale)
    }
}
