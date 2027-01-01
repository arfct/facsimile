import SwiftUI
import UIKit

/// STICKERS, under the sheet: a tap puts one on the middle of what is showing,
/// and one held lifts off and goes where it is let go.
struct StickerDrawer: View {
    let composer: Composer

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
        }
        // The paper they go on, in either appearance.
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .accessibilityIdentifier("STICKER DRAWER")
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

/// A sticker held in the drawer and carried to the sheet. A finger that moves
/// at once scrolls the drawer.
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
            composer.lift(sticker, to: context.converter.location(in: .global), window: press.location(in: nil))
        case .changed:
            composer.lift(sticker, to: context.converter.location(in: .global), window: press.location(in: nil))
        case .ended:
            composer.drop()
        default:
            composer.lifted = nil
        }
    }
}

/// The sticker being carried, over everything, as large as it goes on.
struct LiftedSticker: View {
    let composer: Composer

    var body: some View {
        GeometryReader { geo in
            if let lifted = composer.lifted {
                let origin = geo.frame(in: .global).origin
                let width = lifted.sticker.width * lifted.paper
                Image(decorative: lifted.sticker.image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: width, height: width * lifted.sticker.ratio)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 3)
                    .opacity(lifted.place == nil ? 0.6 : 1)
                    .position(x: lifted.at.x - origin.x, y: lifted.at.y - origin.y)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
