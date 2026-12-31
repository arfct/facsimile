import SwiftUI

/// The bubble's measures, the same for the view and for the size Messages asks for.
enum BubbleLayout {
    /// The height of the app's icon, which Messages draws in the bubble's top
    /// left corner, and its distance from the edges, as measured on iOS 27.2.
    static let badge: CGFloat = 24
    static let inset: CGFloat = 6
    /// The paper starts below the icon.
    static let top = badge + 2 * inset
    /// Room below the paper for its shadow and the bubble's round corners.
    static let bottom: CGFloat = 12
    /// Blank paper above and below the print.
    static let margin: CGFloat = 12
    /// The most of a sheet the thread shows; a longer one is torn off here.
    static let cut: CGFloat = 380

    static func paper(rows: Int, width: CGFloat) -> CGFloat {
        let whole = CGFloat(rows) * (width - 2 * inset) / CGFloat(FaxMessage.dots) + 2 * margin
        return whole > cut + 30 ? cut : whole
    }

    static func height(rows: Int, width: CGFloat) -> CGFloat {
        top + paper(rows: rows, width: width) + bottom
    }
}

/// A fax in the thread: a piece of paper torn off at both ends, below a row
/// with the app's icon on the left and PRINT, or a sent fax's state, on the
/// right. Nothing is drawn behind them, so the thread shows around both.
/// A tap on the paper opens the whole sheet.
struct FaxBubble: View {
    var fax: FaxMessage
    var image: UIImage?
    var failed = false
    var isMine: Bool
    var isKept: Bool
    var onPrint: () -> Void
    var onOpen: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            sheet(width: geo.size.width - 2 * BubbleLayout.inset, height: BubbleLayout.paper(rows: fax.rows, width: geo.size.width))
                .padding(.horizontal, BubbleLayout.inset)
                .padding(.top, BubbleLayout.top)
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
                .overlay(alignment: .topTrailing) { corner }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var corner: some View {
        if isMine {
            TimelineView(.periodic(from: fax.date, by: 1)) { label(StandIn.state(sent: fax.date, now: $0.date), isButton: false) }
                .padding([.top, .trailing], BubbleLayout.inset)
        } else if isKept {
            label("ON THE ROLL", isButton: false)
                .padding([.top, .trailing], BubbleLayout.inset)
        } else {
            Button(action: onPrint) {
                label("PRINT", isButton: true)
                    .padding([.top, .trailing], BubbleLayout.inset)
                    // A finger gets more than the capsule.
                    .padding([.leading, .bottom], 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// As tall as the app's icon, which does not grow with the text size. A
    /// button is black on a light thread and white on a dark one; a state is grey.
    private func label(_ text: String, isButton: Bool) -> some View {
        let dark = scheme == .dark
        return Text(text)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(isButton == dark ? .black : .white)
            .fixedSize()
            .padding(.horizontal, 10).frame(height: BubbleLayout.badge)
            .background(isButton ? (dark ? .white : .black) : Color(white: dark ? 0.2 : 0.9), in: .capsule)
    }

    private func sheet(width: CGFloat, height: CGFloat) -> some View {
        let shape = TornPaper()
        return ZStack(alignment: .top) {
            Palette.paper
            if let image {
                Image(uiImage: image).resizable().interpolation(.high)
                    .frame(width: width, height: CGFloat(fax.rows) * width / CGFloat(FaxMessage.dots))
                    .padding(.top, BubbleLayout.margin)
                    .accessibilityLabel("FAX FROM \(fax.from) TO \(fax.to)")
                    .accessibilityAddTraits(.isButton)
            } else if failed {
                Text("NOT DRAWN").font(.footnote.monospaced()).foregroundStyle(.black).padding(.top, 40)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .clipShape(shape)
        // The tight shadow draws the teeth on a white thread.
        .background(shape.fill(Palette.paper)
            .shadow(color: .black.opacity(0.45), radius: 0.7)
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1))
    }
}

/// PROTOTYPE: nothing is faxed, so these states come from a clock. They are
/// here to see a sent bubble change by itself. The real ones are the receipts.
enum StandIn {
    static func state(sent: Date, now: Date) -> String {
        switch now.timeIntervalSince(sent) {
        case ..<8: "WAITING FOR RECEIVER"
        case ..<16: "DELIVERED"
        default: "PRINTED \((sent + 16).formatted(date: .omitted, time: .shortened))"
        }
    }
}
