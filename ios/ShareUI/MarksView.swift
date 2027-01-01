import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A sheet's paper with the fax's marks over it, in the dots they print in
/// (docs/plans/2026-12-30-draw-and-stickers.md). A mark past the end of the
/// sheet makes it longer, as the renderer does. Only this view follows the
/// marks, so drawing does not lay the form's fields out again.
struct MarkedPaper<Paper: View>: View {
    let composer: Composer
    /// The paper's width, in points.
    let width: CGFloat
    /// The page is the one shown and can be changed.
    let enabled: Bool
    @ViewBuilder var paper: Paper

    var body: some View {
        VStack(spacing: 0) { paper }
            .frame(width: width)
            .frame(minHeight: composer.marks.bottom * width, alignment: .top)
            .background(Color.white)
            .overlay(alignment: .topLeading) { marks }
    }

    private var marks: some View {
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                MarksSurface(composer: composer, strokes: composer.marks.strokes, isDrawing: composer.isDrawing,
                             width: width, enabled: enabled)
                    .accessibilityElement()
                    .accessibilityLabel("DRAWING")
                    .accessibilityValue(composer.marks.strokes.count == 1 ? "1 STROKE" : "\(composer.marks.strokes.count) STROKES")
                    .accessibilityHidden(composer.marks.strokes.isEmpty)
                ForEach(composer.marks.stickers) { sticker($0) }
            }
            // What is past the sheet's sides does not print.
            .clipShape(Rectangle())
            // Touches are `MarksSurface`'s, from the page's scroll view.
            .allowsHitTesting(false)
            if enabled, let placed = composer.selected.flatMap({ composer.marks[$0] }) { selection(placed) }
        }
    }

    private func sticker(_ placed: Marks.Placed) -> some View {
        StickerDots(placed: placed, across: composer.previews.dots)
            .frame(width: placed.bounds.width * width, height: placed.bounds.height * width)
            .accessibilityElement()
            .accessibilityLabel("STICKER \(placed.sticker.name)")
            .accessibilityAddTraits(composer.selected == placed.id ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { composer.selected = placed.id }
            .accessibilityActions {
                if enabled {
                    Button("REMOVE") { composer.remove(sticker: placed.id) }
                    Button("MOVE UP") { nudge(placed) { $0.center.y -= 0.1 } }
                    Button("MOVE DOWN") { nudge(placed) { $0.center.y += 0.1 } }
                    Button("MOVE LEFT") { nudge(placed) { $0.center.x -= 0.1 } }
                    Button("MOVE RIGHT") { nudge(placed) { $0.center.x += 0.1 } }
                    Button("LARGER") { nudge(placed) { $0.move(from: $0.center, to: $0.center, scale: 1.25) } }
                    Button("SMALLER") { nudge(placed) { $0.move(from: $0.center, to: $0.center, scale: 0.8) } }
                    Button("TURN") { nudge(placed) { $0.move(from: $0.center, to: $0.center, turn: .pi / 12) } }
                }
            }
            .position(x: placed.center.x * width, y: placed.center.y * width)
    }

    private func nudge(_ placed: Marks.Placed, _ body: (inout Marks.Placed) -> Void) {
        composer.marks.update(placed.id, body)
    }

    /// Round the sticker selected, with REMOVE on it. Black in either
    /// appearance, as the paper is white in both.
    private func selection(_ placed: Marks.Placed) -> some View {
        let tag = Self.removeFrame(placed, width: width)
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .strokeBorder(Color.black, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .frame(width: placed.size.width * width + 8, height: placed.size.height * width + 8)
                .rotationEffect(.radians(placed.angle))
                .position(x: placed.center.x * width, y: placed.center.y * width)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Button { composer.remove(sticker: placed.id) } label: {
                Text("REMOVE")
                    .font(.footnote.monospaced().weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(width: tag.width, height: tag.height - 12)
                    .background(Color.black, in: Capsule())
                    // Apart from ink under it.
                    .overlay { Capsule().stroke(.white, lineWidth: 2) }
                    .frame(width: tag.width, height: tag.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: tag.midX, y: tag.midY)
        }
    }

    /// REMOVE's place, in points: over the sticker, or under it with no room.
    static func removeFrame(_ placed: Marks.Placed, width: CGFloat) -> CGRect {
        let size = CGSize(width: 84, height: 44)
        let box = placed.bounds
        let x = min(max(0, width - size.width), max(0, placed.center.x * width - size.width / 2))
        let over = box.minY * width - size.height
        return CGRect(origin: CGPoint(x: x, y: over >= 0 ? over : box.maxY * width + 2), size: size)
    }
}

/// A sticker in its printed dots, over the frame of its `bounds`.
private struct StickerDots: View {
    let placed: Marks.Placed
    let across: Int
    @State private var drawn = Drawn()

    /// The last picture, kept until the sticker changes.
    private final class Drawn {
        private var of: (Marks.Placed, Int)?
        private var picture: (dots: MarksDots, image: CGImage)?

        func picture(_ placed: Marks.Placed, _ across: Int) -> (dots: MarksDots, image: CGImage)? {
            if let of, of == (placed, across) { return picture }
            of = (placed, across)
            picture = MarksDots(placed, across: across).flatMap { dots in dots.image.map { (dots, $0) } }
            return picture
        }
    }

    var body: some View {
        GeometryReader { geo in
            if let (dots, image) = drawn.picture(placed, across) {
                let scale = geo.size.width / placed.bounds.width / CGFloat(across)
                let frame = dots.frame(scale: scale)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX - placed.bounds.minX * scale * CGFloat(across),
                            y: frame.minY - placed.bounds.minY * scale * CGFloat(across))
            }
        }
    }
}

/// The strokes, and every touch that makes or moves a mark.
private struct MarksSurface: UIViewRepresentable {
    let composer: Composer
    let strokes: [Marks.Stroke]
    let isDrawing: Bool
    let width: CGFloat
    let enabled: Bool

    func makeUIView(context: Context) -> MarksSurfaceView { MarksSurfaceView(composer: composer) }

    func updateUIView(_ view: MarksSurfaceView, context: Context) {
        view.enabled = enabled
        view.set(strokes: strokes, width: width)
        view.setScrolling(fingers: isDrawing ? 2 : 1)
    }

    static func dismantleUIView(_ view: MarksSurfaceView, coordinator: ()) { view.detach() }
}

/// Draws the strokes and reads the touches. The recognisers are on the page's
/// scroll view and not here: there they see a touch wherever it lands, on a
/// field, a box or a photo, and one they take is taken from what is under it.
/// Any other is left as it was, so fields, boxes and scrolling work as before.
final class MarksSurfaceView: UIView, UIGestureRecognizerDelegate {
    private let composer: Composer
    /// The page is the one shown and can be changed.
    var enabled = false {
        didSet { if enabled { composer.surface = self } }
    }
    private var width: CGFloat = 1
    var paperWidth: CGFloat { width }
    private let ink = CALayer()
    /// The line being drawn.
    private let live = CALayer()
    /// The sheet's sides, where ink stops.
    private let sides = CALayer()
    private var shown: (strokes: [Marks.Stroke], width: CGFloat) = ([], 0)

    private let pencil = MarksRecognizer(types: [.pencil])
    private let finger = MarksRecognizer(types: [.direct, .indirectPointer])
    private lazy var pencilTaps = UIPencilInteraction(delegate: self)
    /// The page's scroll view, then the pager's.
    private var scrolls: [UIScrollView] = []

    /// What a touch is doing.
    private enum Work {
        case draw([CGPoint], Marks.Nib)
        case erase(CGPoint)
        /// Moving a sticker: where the fingers were, and whether they moved.
        case sticker(Marks.Placed.ID, Grip, moved: Bool)
    }

    /// One finger, or two: the point between them, how far apart and at what angle.
    private struct Grip {
        var at: CGPoint
        var apart: CGFloat = 0
        var angle: CGFloat = 0
    }

    private var work: Work?
    /// How far down marks go: over an attached fax, to the cover's end.
    private var limit = Marks.maxHeight

    init(composer: Composer) {
        self.composer = composer
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for line in [ink, live] {
            line.magnificationFilter = .nearest
            line.minificationFilter = .nearest
            // No fade as a line is added.
            line.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer.addSublayer(line)
        }
        sides.backgroundColor = UIColor.black.cgColor
        sides.actions = ["bounds": NSNull(), "position": NSNull()]
        layer.mask = sides
        for recognizer in [pencil, finger] {
            recognizer.owner = self
            recognizer.delegate = self
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Drawing

    func set(strokes: [Marks.Stroke], width: CGFloat) {
        self.width = max(1, width)
        blockScribble()
        guard strokes != shown.strokes || width != shown.width else { return }
        shown = (strokes, width)
        show(strokes, in: ink)
        sides.frame = CGRect(x: 0, y: 0, width: width, height: Marks.maxHeight * width)
    }

    /// The strokes in the dots they print in.
    private func show(_ strokes: [Marks.Stroke], in line: CALayer) {
        let across = composer.previews.dots
        let dots = MarksDots(strokes: strokes, across: across)
        line.contents = dots?.image
        if let dots { line.frame = dots.frame(scale: width / CGFloat(across)) }
    }

    // MARK: The scroll views

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return detach() }
        guard scrolls.isEmpty else { return }
        var above = superview
        while let view = above {
            if let scroll = view as? UIScrollView { scrolls.append(scroll) }
            above = view.superview
        }
        for scroll in scrolls {
            // The stylus never scrolls or pages.
            let types: [UITouch.TouchType] = [.direct, .indirect, .indirectPointer]
            scroll.panGestureRecognizer.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
        }
        scrolls.first?.addGestureRecognizer(pencil)
        scrolls.first?.addGestureRecognizer(finger)
        scrolls.first?.addInteraction(pencilTaps)
        setScrolling(fingers: composer.isDrawing ? 2 : 1)
        DispatchQueue.main.async { [weak self] in self?.blockScribble() }
    }

    func detach() {
        for recognizer in [pencil, finger] { recognizer.view?.removeGestureRecognizer(recognizer) }
        pencilTaps.view?.removeInteraction(pencilTaps)
        scrolls = []
    }

    /// With DRAW on, one finger draws and two scroll.
    func setScrolling(fingers: Int) {
        for scroll in scrolls { scroll.panGestureRecognizer.minimumNumberOfTouches = fingers }
    }

    /// A stylus over a field draws; it does not write in it.
    private func blockScribble() {
        func visit(_ view: UIView) {
            if view is any UITextInput, !view.interactions.contains(where: { ($0 as? UIScribbleInteraction)?.delegate is NoScribble }) {
                view.addInteraction(UIScribbleInteraction(delegate: NoScribble.shared))
            }
            view.subviews.forEach(visit)
        }
        scrolls.first.map(visit)
    }

    private final class NoScribble: NSObject, UIScribbleInteractionDelegate {
        static let shared = NoScribble()
        func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool { false }
    }

    /// A place in the window as one on the sheet, in sheet widths; nil off the
    /// page and beside the sheet. One under the sheet lengthens it, as a line
    /// does, unless a fax is attached there.
    func place(window point: CGPoint) -> CGPoint? {
        guard enabled, let scroll = scrolls.first,
              scroll.bounds.inset(by: scroll.adjustedContentInset).contains(scroll.convert(point, from: nil)) else { return nil }
        let p = convert(point, from: nil)
        let end = composer.attachment == nil ? Marks.maxHeight * width : bounds.height
        guard p.x >= 0, p.x <= width, p.y >= 0, p.y <= end else { return nil }
        return CGPoint(x: p.x / width, y: p.y / width)
    }

    // MARK: Touches

    /// In sheet widths.
    private func place(_ touch: UITouch) -> CGPoint {
        let p = touch.type == .pencil ? touch.preciseLocation(in: self) : touch.location(in: self)
        return CGPoint(x: p.x / width, y: p.y / width)
    }

    /// Whether the marks take a touch that begins; if not it is left to what
    /// is under it.
    fileprivate func begin(_ touch: UITouch, by recognizer: MarksRecognizer) -> Bool {
        guard enabled, work == nil else { return false }
        let p = place(touch)
        let end = bounds.height / width
        limit = composer.attachment == nil ? Marks.maxHeight : end
        if recognizer === finger, !composer.isDrawing { return beginSticker(at: p) }
        // From the sheet, or from just beside it.
        guard p.x > -0.1, p.x < 1.1, p.y > -0.05, p.y < end else { return false }
        if composer.isDrawing, composer.tool == .eraser {
            composer.marks.begin()
            composer.marks.erase(from: p, to: p)
            work = .erase(p)
        } else {
            guard composer.takesMarks else { return false }
            work = .draw([p], composer.nib)
            show([Marks.Stroke(points: [p], nib: composer.nib)], in: live)
        }
        composer.selected = nil
        // A hand resting on the sheet does not scroll it as the stylus draws.
        if recognizer === pencil { for scroll in scrolls { scroll.panGestureRecognizer.isEnabled = false } }
        return true
    }

    private func beginSticker(at p: CGPoint) -> Bool {
        let selected = composer.selected.flatMap { composer.marks[$0] }
        if let selected, MarkedPaper<EmptyView>.removeFrame(selected, width: width).contains(CGPoint(x: p.x * width, y: p.y * width)) {
            return false
        }
        // The one selected first, and a little around it: its line is there.
        let hit = selected.flatMap { $0.contains(p, slop: 12 / width) ? $0 : nil } ?? composer.marks.sticker(at: p, least: 44 / width)
        guard let hit else {
            if composer.selected != nil { composer.selected = nil }
            return false
        }
        composer.marks.begin()
        composer.marks.raise(hit.id)
        work = .sticker(hit.id, Grip(at: p), moved: false)
        return true
    }

    /// A second finger: true when it joins in. Over a drawing it is a scroll:
    /// a line only just begun is dropped, a longer one kept.
    fileprivate func join(_ touches: [UITouch]) -> Bool {
        switch work {
        case .sticker(let id, _, _):
            work = .sticker(id, grip(touches), moved: true)
            return true
        case .draw(let points, let nib):
            let box = Marks.Stroke(points: points, nib: nib).bounds
            finish(keeping: max(box.width, box.height) > 0.1)
            return false
        default:
            finish(keeping: true)
            return false
        }
    }

    private func grip(_ touches: [UITouch]) -> Grip {
        let p = touches.map(place)
        guard p.count > 1 else { return Grip(at: p.first ?? .zero) }
        return Grip(at: CGPoint(x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2),
                    apart: hypot(p[1].x - p[0].x, p[1].y - p[0].y), angle: atan2(p[1].y - p[0].y, p[1].x - p[0].x))
    }

    fileprivate func move(_ touches: [UITouch], event: UIEvent) {
        guard let touch = touches.first else { return }
        switch work {
        case .draw(var points, let nib):
            for t in event.coalescedTouches(for: touch) ?? [touch] {
                let p = place(t)
                if p.y <= limit, let last = points.last, hypot(p.x - last.x, p.y - last.y) > 0.001 { points.append(p) }
            }
            work = .draw(points, nib)
            show([Marks.Stroke(points: points, nib: nib)], in: live)
        case .erase(var last):
            for t in event.coalescedTouches(for: touch) ?? [touch] {
                let p = place(t)
                composer.marks.erase(from: last, to: p)
                last = p
            }
            work = .erase(last)
            set(strokes: composer.marks.strokes, width: width)
        case .sticker(let id, let old, let moved):
            let new = grip(touches)
            // A tap is not a move.
            guard moved || hypot(new.at.x - old.at.x, new.at.y - old.at.y) * width > 8 else { return }
            composer.marks.update(id, limit: limit) {
                $0.move(from: old.at, to: new.at, scale: old.apart > 0 && new.apart > 0 ? new.apart / old.apart : 1,
                        turn: new.angle - old.angle)
            }
            work = .sticker(id, new, moved: true)
        case nil: break
        }
    }

    /// One of two fingers lifted; the other goes on.
    fileprivate func regrip(_ touches: [UITouch]) {
        if case .sticker(let id, _, let moved) = work { work = .sticker(id, grip(touches), moved: moved) }
    }

    fileprivate func finish(keeping: Bool) {
        let done = work
        work = nil
        live.contents = nil
        for scroll in scrolls where !scroll.panGestureRecognizer.isEnabled { scroll.panGestureRecognizer.isEnabled = true }
        switch done {
        case .draw(let points, let nib):
            if keeping { composer.marks.draw(points, with: nib) }
        case .erase:
            composer.marks.end()
        case .sticker(let id, _, let moved):
            composer.marks.end()
            if keeping, !moved { composer.selected = id }
        case nil: return
        }
        // At once, so the line does not blink before SwiftUI's update.
        set(strokes: composer.marks.strokes, width: width)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        recognizer === finger && scrollsWithTwo(other)
    }

    /// Everything else waits until a touch is not for the marks, which is
    /// known as it lands: a box under a line would tick before the line is
    /// taken, and the page would scroll as a sticker moves.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other !== pencil && other !== finger && !scrollsWithTwo(other)
    }

    /// With DRAW on, two fingers scroll after one has begun a line.
    private func scrollsWithTwo(_ other: UIGestureRecognizer) -> Bool {
        composer.isDrawing && scrolls.contains { $0.panGestureRecognizer === other }
    }
}

extension MarksSurfaceView: UIPencilInteractionDelegate {
    /// A double tap on an Apple Pencil, set to switch to the eraser. No
    /// tool in DRAW's bar is filled while it erases.
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        guard enabled, [.switchEraser, .switchPrevious].contains(UIPencilInteraction.preferredTapAction) else { return }
        composer.draw(with: composer.isDrawing && composer.tool == .eraser ? composer.pen : .eraser)
    }
}

/// Follows a touch from the moment it lands, when `owner` takes it, so nothing
/// else reads it first.
private final class MarksRecognizer: UIGestureRecognizer {
    weak var owner: MarksSurfaceView?
    private var held: [UITouch] = []

    init(types: [UITouch.TouchType]) {
        super.init(target: nil, action: nil)
        allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
    }

    /// A touch taken stays taken, and the stylus draws whatever a finger is doing.
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let owner else { return state = .failed }
        var new = Array(touches)
        if held.isEmpty {
            guard let i = new.firstIndex(where: { owner.begin($0, by: self) }) else { return state = .failed }
            held = [new.remove(at: i)]
            state = .began
        }
        for touch in new {
            guard held.count == 1 else { ignore(touch, for: event); continue }
            if owner.join(held + [touch]) { held.append(touch) } else { return state = .ended }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !held.isEmpty else { return }
        owner?.move(held, event: event)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches, keeping: true, event: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches, keeping: false, event: event)
    }

    private func lift(_ touches: Set<UITouch>, keeping: Bool, event: UIEvent) {
        guard !held.isEmpty else { return }
        if keeping { owner?.move(held, event: event) }
        held.removeAll(where: touches.contains)
        if held.isEmpty {
            owner?.finish(keeping: keeping)
            state = keeping ? .ended : .cancelled
        } else {
            owner?.regrip(held)
        }
    }

    override func reset() {
        super.reset()
        // Not when it took nothing: the other recogniser may be at work.
        guard !held.isEmpty else { return }
        held = []
        owner?.finish(keeping: false)
    }
}
