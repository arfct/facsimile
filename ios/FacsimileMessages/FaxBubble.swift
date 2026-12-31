import SwiftUI

/// The bubble's measures, the same for the view and for the size Messages asks for.
enum BubbleLayout {
    static let slot: CGFloat = 44
    static let inset: CGFloat = 10
    /// Room above the torn edge for its shadow: Messages clips at the bubble's edge.
    static let lift: CGFloat = 4
    /// How far the paper runs down behind the slot.
    static let tuck: CGFloat = 6
    /// Blank paper above the print. Messages draws the app's icon over the
    /// bubble's top left corner, so the print starts below it.
    static let head: CGFloat = 30
    /// The icon's height and its distance from the bubble's edges, as measured
    /// on iOS 27.2. PRINT mirrors it in the other corner.
    static let badge: CGFloat = 24
    static let badgeInset: CGFloat = 6
    /// Blank paper below the print.
    static let margin: CGFloat = 12
    /// The most of a sheet the thread shows; the rest is still in the slot.
    static let cut: CGFloat = 380

    static func paper(rows: Int, width: CGFloat) -> (height: CGFloat, isCut: Bool) {
        let whole = CGFloat(rows) * (width - 2 * inset) / CGFloat(FaxMessage.dots) + head + margin
        return whole > cut + 30 ? (cut, true) : (whole, false)
    }

    static func height(rows: Int, width: CGFloat) -> CGFloat {
        lift + paper(rows: rows, width: width).height + slot
    }
}

/// A fax in the thread, as on the app's roll: the paper stands up out of the
/// slot, torn along its top edge, and the slot holds its state. PRINT is on the
/// paper, across from the app's icon.
/// Nothing is drawn behind the paper, so the thread shows around it.
struct FaxBubble: View {
    var fax: FaxMessage
    var image: UIImage?
    var failed = false
    var isMine: Bool
    var isKept: Bool
    var onPrint: () -> Void
    var onOpen: () -> Void
    /// A dark thread is black, and would hide the housing.
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let paper = BubbleLayout.paper(rows: fax.rows, width: geo.size.width)
            VStack(spacing: 0) {
                sheet(width: geo.size.width - 2 * BubbleLayout.inset, height: paper.height + BubbleLayout.tuck)
                    .padding(.top, BubbleLayout.lift).padding(.bottom, -BubbleLayout.tuck)
                slot(isCut: paper.isCut)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .overlay(alignment: .topTrailing) { if !isMine { printButton } }
        }
        .accessibilityElement(children: .contain)
    }

    private func slot(isCut: Bool) -> some View {
        HStack(spacing: 8) {
            if isMine {
                TimelineView(.periodic(from: fax.date, by: 1)) { Text(StandIn.state(sent: fax.date, now: $0.date)) }
            } else {
                Text("FROM \(fax.from)")
            }
            Spacer(minLength: 0)
            if isCut { showAll }
        }
        .font(.footnote.monospaced().weight(.semibold))
        .lineLimit(1).minimumScaleFactor(0.7)
        .foregroundStyle(.white)
        .padding(.leading, 16).padding(.trailing, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: BubbleLayout.slot)
        .background(scheme == .dark ? Color(white: 0.17) : Palette.housing)
    }

    private var showAll: some View {
        Button(action: onOpen) {
            Text("SHOW ALL")
                .fixedSize()
                .padding(.horizontal, 11).frame(height: 28)
                .background(Color(white: scheme == .dark ? 0.32 : 0.24), in: .capsule)
        }
        .buttonStyle(.plain)
    }

    /// The size of the app's icon, which does not grow with the text size.
    private var printButton: some View {
        Button(action: onPrint) {
            Text(isKept ? "ON THE ROLL" : "PRINT")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(isKept ? .black : .white)
                .fixedSize()
                .padding(.horizontal, 10).frame(height: BubbleLayout.badge)
                .background(isKept ? Palette.paper : .black, in: .capsule)
                .overlay { if isKept { Capsule().strokeBorder(Color(white: 0.85), lineWidth: 1) } }
                .padding([.top, .trailing], BubbleLayout.badgeInset)
                // A finger gets more than the capsule.
                .padding([.leading, .bottom], 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // `disabled` would fade the words.
        .allowsHitTesting(!isKept)
    }

    private func sheet(width: CGFloat, height: CGFloat) -> some View {
        let shape = TornPaper(top: true, bottom: false)
        return ZStack(alignment: .top) {
            Palette.paper
            if let image {
                Image(uiImage: image).resizable().interpolation(.high)
                    .frame(width: width, height: CGFloat(fax.rows) * width / CGFloat(FaxMessage.dots))
                    .padding(.top, BubbleLayout.head)
                    .accessibilityLabel("FAX FROM \(fax.from) TO \(fax.to)")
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
