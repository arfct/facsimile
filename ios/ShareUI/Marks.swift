import CoreGraphics
import Foundation

/// What is drawn on a fax's sheet and the stickers put on it
/// (docs/plans/2026-12-30-draw-and-stickers.md). Everything is in sheet
/// widths from the sheet's top left corner, down as well as across, so marks
/// stay where they are on any form and at any size.
struct Marks: Sendable {
    /// What draws a stroke: a pen, or whiteout.
    enum Nib: CaseIterable, Sendable {
        case thin, thick, whiteout

        /// Units of the 192-unit sheet, each 2 dots at SD and 3 at HD.
        var units: Int {
            switch self {
            case .thin: 1
            case .thick: 2
            case .whiteout: 4
            }
        }

        /// Covers what is under it, the form and the text too, and prints as
        /// bare paper.
        var isWhite: Bool { self == .whiteout }

        /// In sheet widths.
        var width: CGFloat { CGFloat(units) / 192 }

        /// How far from a line there can be ink: half the nib, and a layer
        /// pixel for its middle being put on the dots.
        var reach: CGFloat { width / 2 + 1.1 / 1152 }

        /// The same for a tap, which is put on the units of the sheet.
        var tapReach: CGFloat { width / 2 + 3.1 / 1152 }

        /// How far each row of `MarksLayer` pixels goes either side of the
        /// middle. The wider two are whole dots of 576, two pixels each.
        var rows: [Int] {
            switch self {
            case .thin: [1, 2, 3, 3, 2, 1]
            case .thick: Self.thickRows
            case .whiteout: Self.whiteoutRows
            }
        }

        private static let thickRows = dotRows([2, 3, 3, 3, 3, 2])
        private static let whiteoutRows = dotRows([2, 4, 5, 5, 6, 6, 6, 6, 5, 5, 4, 2])
        private static func dotRows(_ half: [Int]) -> [Int] { half.flatMap { [$0 * 2, $0 * 2] } }

        /// A tap: the thinnest is square, one whole unit.
        var tap: [Int] { self == .thin ? [3, 3, 3, 3, 3, 3] : rows }

        /// Where the nib's middle goes for a place in layer pixels, so that
        /// its sides are on the sides of dots of 576, and a tap's on those of
        /// the units of the 192-unit sheet, whole dots at SD and HD.
        func snap(_ at: CGFloat, tap: Bool = false) -> Int {
            let grid = tap ? 6 : 2
            // Off by a little: a level line where two places meet would go to both.
            let to = (at + 0.01) / CGFloat(grid)
            return units % 2 == 1 ? Int(to.rounded(.down)) * grid + grid / 2 : Int((to + 0.5).rounded(.down)) * grid
        }
    }

    /// One line of a nib.
    struct Stroke: Identifiable, Equatable, Sendable {
        let id = UUID()
        let points: [CGPoint]
        let nib: Nib
        /// What it covers, the nib's width with it.
        let bounds: CGRect

        init(points: [CGPoint], nib: Nib = .thin) {
            self.points = points
            self.nib = nib
            let reach = points.count == 1 ? nib.tapReach : nib.reach
            let xs = points.map(\.x), ys = points.map(\.y)
            bounds = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0),
                            height: (ys.max() ?? 0) - (ys.min() ?? 0))
                .insetBy(dx: -reach, dy: -reach)
        }

        static func == (a: Stroke, b: Stroke) -> Bool { a.id == b.id }

        /// Where the nib's middle goes, in `MarksLayer` pixels: along curves
        /// between the middles of the points, where `Nib.snap` puts it, so that
        /// a line is as thick wherever it is.
        func centers() -> [(x: Int, y: Int)] {
            let scale = CGFloat(MarksLayer.width)
            let p = points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
            var out: [(x: Int, y: Int)] = []
            func add(_ q: CGPoint) {
                let c = (x: nib.snap(q.x), y: nib.snap(q.y))
                if let last = out.last, last == c { return }
                out.append(c)
            }
            guard var from = p.first, let last = p.last else { return out }
            if p.count == 1 { return [(nib.snap(from.x, tap: true), nib.snap(from.y, tap: true))] }
            add(from)
            func curve(_ control: CGPoint, _ to: CGPoint) {
                let length = hypot(control.x - from.x, control.y - from.y) + hypot(to.x - control.x, to.y - control.y)
                let steps = max(1, Int(length.rounded(.up)))
                for k in 1...steps {
                    let t = CGFloat(k) / CGFloat(steps), u = 1 - t
                    add(CGPoint(x: u * u * from.x + 2 * u * t * control.x + t * t * to.x,
                                y: u * u * from.y + 2 * u * t * control.y + t * t * to.y))
                }
                from = to
            }
            func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            for i in 1..<max(1, p.count) { curve(i == 1 ? middle(from, middle(p[0], p[1])) : p[i - 1], middle(p[i - 1], p[i])) }
            curve(middle(from, last), last)
            return out
        }

        /// Whether it comes within `reach` of the line from `a` to `b`.
        func touches(_ a: CGPoint, _ b: CGPoint, reach: CGFloat) -> Bool {
            let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                .insetBy(dx: -reach, dy: -reach)
            guard bounds.intersects(box), let first = points.first else { return false }
            let near = reach + nib.width / 2
            if points.count == 1 { return Self.distance(first, a, b) <= near }
            return zip(points, points.dropFirst()).contains { Self.distance($0, $1, a, b) <= near }
        }

        /// From the point `p` to the line `a` to `b`.
        private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
            let t = length > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length)) : 0
            return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
        }

        /// Between the lines `a` to `b` and `c` to `d`.
        private static func distance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
            func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat { (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
            if side(a, b, c) * side(a, b, d) < 0, side(c, d, a) * side(c, d, b) < 0 { return 0 }
            return min(distance(a, c, d), distance(b, c, d), distance(c, a, b), distance(d, a, b))
        }
    }

    /// A sticker on the sheet.
    struct Placed: Identifiable, Equatable, Sendable {
        let id: UUID
        let sticker: Sticker
        var center: CGPoint
        var width: CGFloat
        /// Clockwise, in radians.
        var angle: CGFloat = 0

        var size: CGSize { CGSize(width: width, height: width * sticker.ratio) }

        /// What it covers, turned.
        var bounds: CGRect {
            let c = abs(cos(angle)), s = abs(sin(angle))
            let w = size.width * c + size.height * s, h = size.width * s + size.height * c
            return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        }

        /// Whether `p` is on it, or within `slop` of it. A small one is
        /// `least` across at least.
        func contains(_ p: CGPoint, slop: CGFloat = 0, least: CGFloat = 0) -> Bool {
            let dx = p.x - center.x, dy = p.y - center.y
            let x = dx * cos(angle) + dy * sin(angle), y = dy * cos(angle) - dx * sin(angle)
            return abs(x) <= max(size.width, least) / 2 + slop && abs(y) <= max(size.height, least) / 2 + slop
        }

        /// Moved with a finger, or with two: `from` to `to` between them,
        /// `scale` times as large and turned by `turn` about that point.
        mutating func move(from: CGPoint, to: CGPoint, scale: CGFloat = 1, turn: CGFloat = 0) {
            let wide = min(Marks.stickerWidths.upperBound, max(Marks.stickerWidths.lowerBound, width * scale))
            let k = wide / width
            let dx = (center.x - from.x) * k, dy = (center.y - from.y) * k
            center = CGPoint(x: to.x + dx * cos(turn) - dy * sin(turn), y: to.y + dx * sin(turn) + dy * cos(turn))
            width = wide
            angle += turn
        }
    }

    /// How far around its middle the eraser reaches.
    static let eraser: CGFloat = 8.0 / 384
    /// How far down a sheet marks go: the renderer's `MAX_LAYER`.
    static let maxHeight: CGFloat = 20
    static let stickerWidths: ClosedRange<CGFloat> = 0.04...1.5

    private struct Contents: Equatable {
        /// Each over those before it.
        var strokes: [Stroke] = []
        /// The last on top.
        var stickers: [Placed] = []
    }

    private var contents = Contents()
    /// What it was before each change, for UNDO.
    private var history: [Contents] = []
    /// What it was when a change of several steps began.
    private var before: Contents?

    var strokes: [Stroke] { contents.strokes }
    var stickers: [Placed] { contents.stickers }
    var isEmpty: Bool { strokes.isEmpty && stickers.isEmpty }
    var canUndo: Bool { !history.isEmpty }

    /// Just under the last mark; 0 with none.
    var bottom: CGFloat {
        let all = strokes.map(\.bounds.maxY) + stickers.map(\.bounds.maxY)
        return min(Self.maxHeight, max(0, all.max() ?? 0))
    }

    subscript(id: Placed.ID) -> Placed? { stickers.first { $0.id == id } }

    /// The sticker on top at `p`.
    func sticker(at p: CGPoint, least: CGFloat = 0) -> Placed? {
        stickers.last { $0.contains(p) } ?? stickers.last { $0.contains(p, least: least) }
    }

    // MARK: Changes

    /// Everything until `end` is one change to UNDO.
    mutating func begin() {
        if before == nil { before = contents }
    }

    mutating func end() {
        guard let old = before else { return }
        before = nil
        if old != contents { history.append(old) }
    }

    private mutating func change(_ body: (inout Contents) -> Void) {
        let alone = before == nil
        if alone { begin() }
        body(&contents)
        if alone { end() }
    }

    /// Keeps a line, unless none of it is on the sheet.
    mutating func draw(_ points: [CGPoint], with nib: Nib = .thin) {
        let stroke = Stroke(points: points, nib: nib)
        guard !points.isEmpty, stroke.bounds.intersects(CGRect(x: 0, y: 0, width: 1, height: Self.maxHeight)) else { return }
        change { $0.strokes.append(stroke) }
    }

    /// Removes the strokes the eraser touches between `a` and `b`; no sticker.
    mutating func erase(from a: CGPoint, to b: CGPoint) {
        guard strokes.contains(where: { $0.touches(a, b, reach: Self.eraser) }) else { return }
        change { $0.strokes.removeAll { $0.touches(a, b, reach: Self.eraser) } }
    }

    @discardableResult
    mutating func put(_ sticker: Sticker, at center: CGPoint) -> Placed.ID {
        let placed = Placed(id: UUID(), sticker: sticker, center: center, width: sticker.width)
        change { $0.stickers.append(placed) }
        return placed.id
    }

    /// Touched: on top of the others.
    mutating func raise(_ id: Placed.ID) {
        change {
            guard let i = $0.stickers.firstIndex(where: { $0.id == id }) else { return }
            $0.stickers.append($0.stickers.remove(at: i))
        }
    }

    /// Changes one sticker. Its middle stays on the sheet, above `limit`.
    mutating func update(_ id: Placed.ID, limit: CGFloat = maxHeight, _ body: (inout Placed) -> Void) {
        change {
            guard let i = $0.stickers.firstIndex(where: { $0.id == id }) else { return }
            body(&$0.stickers[i])
            let c = $0.stickers[i].center
            $0.stickers[i].center = CGPoint(x: min(1, max(0, c.x)), y: min(limit, max(0, c.y)))
        }
    }

    mutating func remove(_ id: Placed.ID) {
        change { $0.stickers.removeAll { $0.id == id } }
    }

    /// Takes back the last change.
    mutating func undo() {
        end()
        if let last = history.popLast() { contents = last }
    }
}
