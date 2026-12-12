import SwiftUI

/// The roll: receipt paper on a plain ground, coming out of a printer's slot
/// at the bottom of the screen, each fax torn from the next. The newest fax
/// is nearest the slot. There is nothing else in the feed.
struct RollView: View {
    @Environment(Station.self) private var station
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onSetup: () -> Void
    var onCompose: () -> Void
    /// Long press on a fax with a sender's handle: REPLY and ADD SENDER.
    var onReply: (Recipient) -> Void = { _ in }
    var onAddSender: (DeepLink) -> Void = { _ in }

    /// Rows of the printing fax out of the slot so far, and blank rows fed after it.
    @State private var printedRows: CGFloat = 0
    @State private var tailRows: CGFloat = 0
    @State private var feedTask: Task<Void, Never>?

    /// The paper is 58 mm with 48 mm printed: 384 dots and 24 dots each side.
    static let printDots = 384
    static let marginDots = 24
    static var paperDots: Int { printDots + 2 * marginDots }
    /// Blank paper fed past the tear bar after each fax.
    static let tailDots: CGFloat = 56
    /// Dots a second: about 25 mm/s at 8 dots/mm, a calm thermal printer.
    static let dotsPerSecond: CGFloat = 200

    static let slotHeight: CGFloat = 64
    /// Blank paper above a fax, left by the feed after the one before it.
    static let headDots: CGFloat = 16
    /// The gap between two torn pieces, and the lip of paper above the slot.
    static let tear: CGFloat = 10
    static let lip: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let pt = DotScale.pointsPerDot(width: geo.size.width - 24, dots: Self.paperDots, displayScale: displayScale)
                ?? (geo.size.width / CGFloat(Self.paperDots))
            ZStack(alignment: .bottom) {
                Palette.ground.ignoresSafeArea()
                ScrollView(.vertical) {
                    paper(pt: pt)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: geo.size.height - Self.slotHeight, alignment: .bottom)
                }
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .defaultScrollAnchor(.bottom, for: .alignment)
                .padding(.bottom, Self.slotHeight)
                slot(paperWidth: CGFloat(Self.paperDots) * pt)
            }
        }
        .onChange(of: station.printing?.id, initial: true) { _, id in
            if id != nil { feed() }
        }
    }

    // MARK: Paper

    private func paper(pt: CGFloat) -> some View {
        let width = CGFloat(Self.paperDots) * pt
        let waiting = Set(station.printQueue.map(\.id))
        let shown = station.faxes.filter { !waiting.contains($0.id) }
        return VStack(spacing: 0) {
            ForEach(shown) { fax in
                faxRow(fax, pt: pt, width: width)
            }
            // The paper still inside the printer, a lip above the slot, torn
            // where the last fax came off. While a fax prints it is part of
            // that fax's piece.
            if station.printing == nil {
                piece(TornPaper(top: true, bottom: false), width: width) {
                    Palette.paper.frame(width: width, height: Self.lip)
                }
            }
        }
    }

    /// One piece of paper, with its shadow.
    private func piece(_ shape: TornPaper, width: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        content()
            .clipShape(shape)
            .background(shape.fill(Palette.paper).shadow(color: .black.opacity(0.22), radius: 3, y: 1))
    }

    /// Each fax is its own piece, torn from the one after it. The one
    /// printing is still on the roll: its piece runs down into the slot, as
    /// tall as the torn piece, the gap and the lip will be, so nothing moves
    /// when it is cut.
    @ViewBuilder
    private func faxRow(_ fax: SavedFax, pt: CGFloat, width: CGFloat) -> some View {
        let isPrinting = station.printing?.id == fax.id
        let rows = CGFloat(fax.height) * CGFloat(Self.printDots) / CGFloat(max(fax.width, 1))
        let visibleRows = isPrinting ? min(printedRows, rows) : rows
        let tail = isPrinting ? tailRows : Self.tailDots
        piece(TornPaper(top: true, bottom: !isPrinting), width: width) {
            VStack(spacing: 0) {
                Palette.paper.frame(width: width, height: Self.headDots * pt)
                Palette.paper
                    .frame(width: width, height: visibleRows * pt)
                    .overlay(alignment: .top) {
                        if let image = station.image(for: fax) {
                            Image(uiImage: image)
                                .resizable()
                                .interpolation(.none)
                                .antialiased(false)
                                .frame(width: CGFloat(Self.printDots) * pt, height: rows * pt)
                        }
                    }
                    .clipped()
                Palette.paper.frame(width: width, height: tail * pt + (isPrinting ? Self.tear + Self.lip : 0))
            }
        }
        .padding(.bottom, isPrinting ? 0 : Self.tear)
        .accessibilityElement()
        .accessibilityLabel(Self.label(for: fax))
        .modifier(SenderMenu(from: isPrinting ? nil : fax.from, onReply: onReply, onAddSender: onAddSender))
    }

    static func label(for fax: SavedFax) -> String {
        var parts = ["FAX"]
        if let name = fax.from?.name { parts.append("FROM \(name)") }
        if let ref = fax.ref { parts.append(ref) }
        return parts.joined(separator: " ")
    }

    // MARK: The slot

    private func slot(paperWidth: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Palette.housing
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
                .ignoresSafeArea(edges: .bottom)
            // The tear bar: a serrated edge across the paper's path.
            TearBar()
                .fill(Color(white: 0.55))
                .frame(width: paperWidth + 16, height: 6)
                .offset(y: -3)
            HStack {
                Button(action: onCompose) {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("SEND A FAX")
                Spacer()
                Button(action: onSetup) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("STATION")
            }
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(Color(white: 0.45))
            .padding(.horizontal, 22)
            .padding(.top, 22)
        }
        .frame(height: Self.slotHeight)
    }

    // MARK: Feeding

    private func feed() {
        guard let fax = station.printing else { return }
        feedTask?.cancel()
        let rows = CGFloat(fax.height) * CGFloat(Self.printDots) / CGFloat(max(fax.width, 1))
        printedRows = 0
        tailRows = 0
        let sounds = PrinterSounds.shared
        feedTask = Task { @MainActor in
            sounds.handshake()
            Log.debug.info("Printing \(fax.id, privacy: .public), \(Int(rows)) rows, reduce motion \(reduceMotion)")
            try? await Task.sleep(for: .seconds(sounds.handshakeDuration))
            if reduceMotion {
                printedRows = rows
                tailRows = Self.tailDots
            } else {
                sounds.startMotor()
                let total = rows + Self.tailDots
                let start = Date()
                while !Task.isCancelled {
                    let fed = min(total, CGFloat(Date().timeIntervalSince(start)) * Self.dotsPerSecond)
                    printedRows = min(fed, rows)
                    tailRows = max(0, fed - rows)
                    if fed >= total { break }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            sounds.cut()
            Log.debug.info("Printed \(fax.id, privacy: .public)")
            try? await Task.sleep(for: .milliseconds(400))
            station.finishedPrinting()
        }
    }
}

/// Long press on a fax whose sender has a handle offers REPLY and ADD
/// SENDER. A fax without one has no menu (house rule: no `...` buttons).
struct SenderMenu: ViewModifier {
    var from: Party?
    var onReply: (Recipient) -> Void
    var onAddSender: (DeepLink) -> Void

    func body(content: Content) -> some View {
        if let from, let handle = from.handle.flatMap(DeepLink.normalize(handle:)) {
            content
                .contentShape(.contextMenuPreview, Rectangle())
                .contextMenu {
                    Button("REPLY", systemImage: "arrowshape.turn.up.left") {
                        onReply(Recipient(person: handle, name: from.name))
                    }
                    Button("ADD SENDER", systemImage: "person.badge.plus") {
                        onAddSender(DeepLink(handle: handle, name: from.name))
                    }
                }
                .accessibilityAction(named: "REPLY") { onReply(Recipient(person: handle, name: from.name)) }
                .accessibilityAction(named: "ADD SENDER") { onAddSender(DeepLink(handle: handle, name: from.name)) }
        } else {
            content
        }
    }
}

/// The tear bar's teeth.
struct TearBar: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        var x = rect.minX
        let tooth: CGFloat = 5
        while x < rect.maxX {
            p.addLine(to: CGPoint(x: x + tooth / 2, y: rect.minY))
            p.addLine(to: CGPoint(x: min(rect.maxX, x + tooth), y: rect.maxY))
            x += tooth
        }
        p.closeSubpath()
        return p
    }
}
