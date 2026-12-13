import SwiftUI
import UIKit
import WidgetKit

/// Colours shared by the roll and the widget. The paper is white in both
/// appearances; the roll's ground darkens in dark mode.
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

/// A piece of paper torn off the roll on the printer's tear bar: even teeth
/// along the top, the bottom, or both. The teeth of a bottom edge fit those
/// of the top edge of the piece below it.
struct TornPaper: Shape {
    var top = true
    var bottom = true

    static let tooth: CGFloat = 5
    static let depth: CGFloat = 3

    func path(in rect: CGRect) -> Path {
        // The teeth, as offsets from an edge's outer line: 0 at a point, 1 in a notch.
        var teeth: [(x: CGFloat, notch: CGFloat)] = [(rect.minX, 1)]
        var x = rect.minX
        while x < rect.maxX {
            teeth.append((min(rect.maxX, x + Self.tooth / 2), 0))
            teeth.append((min(rect.maxX, x + Self.tooth), 1))
            x += Self.tooth
        }
        var p = Path()
        if top {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY + Self.depth))
            for t in teeth.dropFirst() { p.addLine(to: CGPoint(x: t.x, y: rect.minY + t.notch * Self.depth)) }
        } else {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        if bottom {
            for t in teeth.reversed() { p.addLine(to: CGPoint(x: t.x, y: rect.maxY - Self.depth + t.notch * Self.depth)) }
        } else {
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        p.closeSubpath()
        return p
    }
}

/// The latest fax as the widget shows it: one print torn off the roll, set in
/// from the widget's edges with a shadow around it and nothing behind it, so
/// the widget's glass shows. Top of the sheet first.
///
/// - A sheet that fits ends in a torn edge and is centred vertically. A
///   longer one starts at the top inset and runs off the bottom of the widget.
/// - `.hard` (medium, large): each dot is a whole number of device pixels, the
///   largest that fits inside the inset, drawn with no smoothing.
/// - `.smooth` (small): the sheet is scaled down to the width inside the
///   inset, smoothed.
struct FaxSheetView: View {
    enum Fit { case hard, smooth }

    var image: UIImage?
    var dots: Int = 384
    var fit: Fit
    /// The space between the print and the widget's edges.
    var inset: CGFloat = 14

    /// Blank paper above and below the sheet, clear of the teeth.
    static let head: CGFloat = 8

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let room = max(0, size.width - 2 * inset)
            let hard = fit == .hard ? DotScale.pointsPerDot(width: room, dots: dots, displayScale: displayScale) : nil
            let pt = hard ?? room / CGFloat(dots)
            let width = CGFloat(dots) * pt
            let rows = image.map { Self.rows(of: $0, dots: dots) * pt }
            // Blank paper fills the inset; a sheet is as tall as it is.
            let whole = rows.map { $0 + 2 * Self.head } ?? size.height - 2 * inset
            let fits = whole <= size.height - 2 * inset
            let height = fits ? whole : size.height - inset
            let shape = TornPaper(top: true, bottom: fits)
            ZStack(alignment: .top) {
                shape.fill(Palette.paper)
                    .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                if let image, let rows {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(hard == nil ? .high : .none)
                        .antialiased(hard == nil)
                        .widgetAccentedRenderingMode(.fullColor)
                        .frame(width: width, height: rows)
                        .padding(.top, Self.head)
                        .frame(width: width, height: height, alignment: .top)
                        .clipShape(shape)
                }
            }
            .frame(width: width, height: height)
            .frame(width: size.width, height: size.height, alignment: .top)
            .offset(y: fits ? (size.height - height) / 2 : inset)
        }
    }

    /// The sheet's height in dots: its pixel rows, scaled if it is not
    /// exactly `dots` pixels wide.
    static func rows(of image: UIImage, dots: Int) -> CGFloat {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        return w > 0 ? h * CGFloat(dots) / w : 0
    }
}
