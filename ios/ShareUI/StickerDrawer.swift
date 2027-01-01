import SwiftUI
import UIKit

/// STICKERS, a sheet that scrolling takes to full height: a tap puts one on the
/// middle of what is showing, and one held lifts off and goes where it is let
/// go. Either closes it.
struct StickerDrawer: View {
    let composer: Composer
    @State private var detent = Self.short

    private static let short = PresentationDetent.height(320)
    private static let full = PresentationDetent.custom(Full.self)

    /// As tall as it goes without the system's setting the view behind it
    /// back, which would move the page a sticker is carried to.
    private struct Full: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? { context.maxDetentValue - 1 }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: StickerCell.side), spacing: 4)], spacing: 4) {
                ForEach(composer.stickers) { sticker in
                    StickerCell(sticker: sticker, isLifted: composer.lifted?.sticker == sticker)
                        .onTapGesture { composer.put(sticker) }
                        .gesture(StickerLift(composer: composer, sticker: sticker))
                        .accessibilityElement()
                        .accessibilityLabel(sticker.name)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { composer.put(sticker) }
                }
            }
            .padding(8)
            .padding(.top, 16)
        }
        .accessibilityIdentifier("STICKER DRAWER")
        .presentationDetents([Self.short, Self.full], selection: $detent)
        .presentationDragIndicator(.visible)
        // The paper they go on, in either appearance.
        .presentationBackground(Color.white)
        .environment(\.colorScheme, .light)
    }
}

/// One sticker, each of its pixels the same whole number of the screen's.
private struct StickerCell: View {
    static let side: CGFloat = 72
    private static let room: CGFloat = 60

    let sticker: Sticker
    let isLifted: Bool
    @State private var image: CGImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            Color.clear
            if let image {
                let pixel = max(1, (Self.room * displayScale / CGFloat(max(image.width, image.height))).rounded(.down)) / displayScale
                let fit = min(1, Self.room / (CGFloat(max(image.width, image.height)) * pixel))
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: CGFloat(image.width) * pixel * fit, height: CGFloat(image.height) * pixel * fit)
                    .opacity(isLifted ? 0.25 : 1)
            }
        }
        .frame(height: Self.side)
        .contentShape(Rectangle())
        .task {
            guard image == nil else { return }
            let sticker = sticker
            image = await Task.detached(priority: .userInitiated) { sticker.image }.value
        }
    }
}

/// A sticker held in the drawer and carried to the page. A finger that moves
/// at once scrolls the drawer. The drawer is out of sight meanwhile but stays
/// open, as closing it would end the touch.
private struct StickerLift: UIGestureRecognizerRepresentable {
    let composer: Composer
    let sticker: Sticker

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.2
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        switch press.state {
        case .began:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            composer.lift(sticker, to: press.location(in: nil))
            if composer.lifted != nil { show(false, sheetOf: press.view) }
        case .changed:
            composer.lift(sticker, to: press.location(in: nil))
        case .ended:
            if !composer.drop() { show(true, sheetOf: press.view) }
        default:
            composer.lifted = nil
            show(true, sheetOf: press.view)
        }
    }

    private func show(_ shown: Bool, sheetOf view: UIView?) {
        let controller = sequence(first: view as UIResponder?, next: { $0?.next }).lazy.compactMap { $0 as? UIViewController }.first
        guard let container = controller?.sheetPresentationController?.containerView else { return }
        UIView.animate(withDuration: 0.15) { container.alpha = shown ? 1 : 0 }
    }
}

/// The sticker being carried, over everything, as large as it goes on. In
/// UIKit, as the finger is in another presentation: the window is what they share.
struct LiftedSticker: UIViewRepresentable {
    let composer: Composer

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        let art = CALayer()
        art.magnificationFilter = .nearest
        art.minificationFilter = .nearest
        art.shadowOpacity = 0.35
        art.shadowRadius = 4
        art.shadowOffset = CGSize(width: 0, height: 3)
        art.isHidden = true
        view.layer.addSublayer(art)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard let art = view.layer.sublayers?.first else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let lifted = composer.lifted else {
            art.isHidden = true
            art.contents = nil
            return
        }
        let width = lifted.sticker.width * lifted.paper
        art.contents = lifted.sticker.image
        art.bounds = CGRect(x: 0, y: 0, width: width, height: width * lifted.sticker.ratio)
        art.position = view.convert(lifted.at, from: nil)
        art.opacity = lifted.place == nil ? 0.6 : 1
        art.isHidden = false
    }
}
