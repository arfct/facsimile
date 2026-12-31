import SwiftUI

/// The bubble's measures, the same for the view and for the size Messages asks for.
enum BubbleLayout {
    static let slot: CGFloat = 40
    /// Messages draws the app's icon over the bubble's top left corner.
    static let badge: CGFloat = 46
    static let inset: CGFloat = 10
    /// How far the paper starts up inside the slot.
    static let tuck: CGFloat = 6
    static let head: CGFloat = 12
    /// The most of a sheet the thread shows; a longer one is torn off here.
    static let cut: CGFloat = 380
    static let more: CGFloat = 30
    static let foot: CGFloat = 8

    static func paper(rows: Int, width: CGFloat) -> (height: CGFloat, isCut: Bool) {
        let whole = CGFloat(rows) * (width - 2 * inset) / CGFloat(FaxMessage.dots) + 2 * head
        return whole > cut + more ? (cut, true) : (whole, false)
    }

    static func height(rows: Int, width: CGFloat) -> CGFloat {
        let paper = paper(rows: rows, width: width)
        return slot - tuck + paper.height + (paper.isCut ? more : 0) + foot
    }
}

/// A fax in the thread: the slot with its state, and the paper hanging out of it.
struct FaxBubble: View {
    var fax: FaxMessage
    var image: UIImage?
    var failed = false
    var isMine: Bool
    var isKept: Bool
    var onPrint: () -> Void
    var onOpen: () -> Void

    var body: some View {
        GeometryReader { geo in
            let paper = BubbleLayout.paper(rows: fax.rows, width: geo.size.width)
            VStack(spacing: 0) {
                slot.zIndex(1)
                sheet(width: geo.size.width - 2 * BubbleLayout.inset, height: paper.height)
                    .padding(.top, -BubbleLayout.tuck)
                if paper.isCut {
                    Text("SHOW ALL").font(.footnote.monospaced().weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity).frame(height: BubbleLayout.more)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        }
        .accessibilityElement(children: .contain)
    }

    private var slot: some View {
        HStack {
            if isMine {
                TimelineView(.periodic(from: fax.date, by: 1)) { Text(StandIn.state(sent: fax.date, now: $0.date)) }
            } else {
                Text("FROM \(fax.from)")
                Spacer()
                Button(action: onPrint) {
                    Text(isKept ? "ON THE ROLL" : "PRINT")
                        .foregroundStyle(isKept ? .white : .black)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(isKept ? .clear : .white, in: .capsule)
                }
                .buttonStyle(.plain).disabled(isKept)
            }
        }
        .font(.footnote.monospaced().weight(.semibold))
        .lineLimit(1).minimumScaleFactor(0.7)
        .foregroundStyle(.white)
        .padding(.leading, BubbleLayout.badge).padding(.trailing, 14).padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: BubbleLayout.slot)
        .background(alignment: .bottom) { Capsule().fill(Color(white: 0.3)).frame(height: 3).padding(.horizontal, 8).padding(.bottom, 5) }
        .background(Palette.housing, in: .rect(cornerRadius: 13))
    }

    private func sheet(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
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
        .clipShape(TornPaper(top: false, bottom: true))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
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
