import SwiftUI
import UIKit

/// Colours shared by the roll and the widget. The paper is white in both
/// appearances; the ground darkens in dark mode.
enum Palette {
    static let paper = Color.white
    static let ground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.16, alpha: 1) : UIColor(white: 0.86, alpha: 1)
    })
    static let housing = Color(white: 0.07)
}

/// Whole device pixels per dot, so a 1-bit sheet stays hard.
enum DotScale {
    /// The largest whole number of device pixels per dot with `dots` fitting
    /// in `width` points, as points per dot; nil when not even one fits.
    static func pointsPerDot(width: CGFloat, dots: Int, displayScale: CGFloat) -> CGFloat? {
        guard width > 0, dots > 0, displayScale > 0 else { return nil }
        let pixels = (width * displayScale / CGFloat(dots)).rounded(.down)
        guard pixels >= 1 else { return nil }
        return pixels / displayScale
    }
}

/// The latest fax as the widget shows it, top of the sheet first, the rest
/// cut off at the bottom.
///
/// - `.hard` (medium, large): each dot is a whole number of device pixels, the
///   largest that fits, drawn with no smoothing; the sheet is a centred strip
///   of paper on the ground.
/// - `.smooth` (small): the sheet is scaled down to the full width, smoothed.
struct FaxSheetView: View {
    enum Fit { case hard, smooth }

    var image: UIImage?
    var dots: Int = 384
    var fit: Fit

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            switch fit {
            case .smooth:
                paper(width: size.width, height: size.height) {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: size.width,
                                   height: Self.rows(of: image, dots: dots) * size.width / CGFloat(dots))
                    }
                }
            case .hard:
                if let pt = DotScale.pointsPerDot(width: size.width, dots: dots, displayScale: displayScale) {
                    let sheetWidth = CGFloat(dots) * pt
                    ZStack(alignment: .top) {
                        Palette.ground
                        paper(width: sheetWidth, height: size.height) {
                            if let image {
                                Image(uiImage: image)
                                    .resizable()
                                    .interpolation(.none)
                                    .antialiased(false)
                                    .frame(width: sheetWidth, height: Self.rows(of: image, dots: dots) * pt)
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height)
                } else {
                    FaxSheetView(image: image, dots: dots, fit: .smooth)
                }
            }
        }
    }

    /// The sheet's height in dots: its pixel rows, scaled if it is not
    /// exactly `dots` pixels wide.
    static func rows(of image: UIImage, dots: Int) -> CGFloat {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        return w > 0 ? h * CGFloat(dots) / w : 0
    }

    private func paper(width: CGFloat, height: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        ZStack(alignment: .top) {
            Palette.paper
            content()
        }
        .frame(width: width, height: height, alignment: .top)
        .clipped()
    }
}
