import SwiftUI

/// The roll: receipt paper on a plain ground, coming out of a printer's slot
/// at the bottom of the screen, each fax torn from the next. The newest fax
/// is nearest the slot. There is nothing else in the feed.
struct RollView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onSetup: () -> Void
    var onCompose: () -> Void
    /// Long press on a fax with a sender's handle: REPLY and ADD SENDER.
    var onReply: (Recipient) -> Void = { _ in }
    var onAddSender: (DeepLink) -> Void = { _ in }
    /// Long press on a received fax whose source is kept: FORWARD.
    var onForward: (SavedFax) -> Void = { _ in }
    /// Long press on a sent fax: SEND AGAIN.
    var onSendAgain: (SentFax) -> Void = { _ in }

    /// Rows of the printing fax out of the slot so far, and blank rows fed after it.
    @State private var printedRows: CGFloat = 0
    @State private var tailRows: CGFloat = 0
    @State private var feedTask: Task<Void, Never>?
    /// Rows, and blank rows after them, out of the slot of a fax just sent.
    @State private var sentRows: CGFloat = 0
    /// RECEIVED or SENT (docs/plans/2026-12-13-sent-faxes.md).
    @State private var mode: Mode = Self.initialMode
    /// The top of each piece on the roll, in the scroll content's coordinates: the detents.
    @State private var tops: [String: CGFloat] = [:]
    /// The slot's housing as it shows, down to the bottom edge of the screen.
    @State private var housingHeight: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase

    enum Mode: String, CaseIterable, Identifiable {
        case received
        case sent

        var id: String { rawValue }
        var label: String { self == .received ? "RECEIVED" : "SENT" }
    }

    /// `FACSIMILE_ROLL=sent` in a debug build opens on SENT.
    private static var initialMode: Mode {
        #if DEBUG
        ProcessInfo.processInfo.environment["FACSIMILE_ROLL"] == "sent" ? .sent : .received
        #else
        .received
        #endif
    }

    /// The paper is 58 mm with 48 mm printed: 384 dots and 24 dots each side.
    static let printDots = 384
    static let marginDots = 24
    static var paperDots: Int { printDots + 2 * marginDots }
    /// Blank paper fed past the tear bar after each fax.
    static let tailDots: CGFloat = 56
    /// Dots a second: about 25 mm/s at 8 dots/mm, a calm thermal printer.
    static let dotsPerSecond: CGFloat = 200

    /// The widest the paper is drawn: 432 dots at 3 device pixels a dot on a 3x screen.
    static let maxPaperWidth: CGFloat = 432

    static let slotHeight: CGFloat = 72
    /// The slot's buttons: a 24-point icon in a 48-point circle.
    static let buttonSize: CGFloat = 48
    static let iconSize: CGFloat = 24
    /// Blank paper above a fax, left by the feed after the one before it.
    static let headDots: CGFloat = 16
    /// The gap between two torn pieces, and the lip of paper above the slot.
    nonisolated static let tear: CGFloat = 28
    /// Between a fax's paper and its print status under it.
    static let statusGap: CGFloat = 8
    static let lip: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            // No wider than `maxPaperWidth`, so a wide screen (a foldable's
            // inner display) shows the paper at the size its outer one does.
            let room = min(geo.size.width - 24, Self.maxPaperWidth)
            let pt = DotScale.points(dots: Self.paperDots, width: room, displayScale: displayScale)
            // The paper centred on a whole device pixel.
            let inset = DotScale.inset(centring: CGFloat(Self.paperDots) * pt, in: geo.size.width, displayScale: displayScale)
            ZStack(alignment: .bottom) {
                Palette.ground.ignoresSafeArea()
                ScrollView(.vertical) {
                    Group {
                        if mode == .sent { sentPaper(pt: pt) } else { paper(pt: pt) }
                    }
                        .padding(.leading, inset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(minHeight: geo.size.height - Self.slotHeight - Self.lip, alignment: .bottom)
                        .coordinateSpace(.named(Self.rollSpace))
                        .onPreferenceChange(PieceTops.self) { tops = $0 }
                }
                .scrollIndicators(.hidden)
                // A scroll that comes to rest near the top of a fax settles on it.
                .scrollTargetBehavior(Detents(tops: Array(tops.values)))
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .defaultScrollAnchor(.bottom, for: .alignment)
                // The roll ends at the lip, but scrolls on behind it into the slot.
                .contentMargins(.bottom, Self.lip, for: .scrollContent)
                .padding(.bottom, Self.slotHeight)
                VStack(spacing: 0) {
                    lip(width: CGFloat(Self.paperDots) * pt)
                        .padding(.leading, inset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    slot(paperWidth: CGFloat(Self.paperDots) * pt)
                }
            }
        }
        .onChange(of: machine.printing?.id, initial: true) { _, id in
            if id != nil {
                // A fax coming in is shown coming in.
                mode = .received
                feed()
            }
        }
        .onChange(of: machine.arriving, initial: true) { _, id in
            if id != nil {
                sentRows = 0
                mode = .sent
            }
        }
        // Drawn: it comes out of the slot at the printer's pace.
        .task(id: machine.sent.first { $0.id == machine.arriving && $0.isRendered }?.id) { await feedSent() }
        .onChange(of: mode, initial: true) { _, mode in
            if mode == .sent { machine.refreshSent() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, mode == .sent { machine.refreshSent() }
        }
    }

    // MARK: Sent

    /// The faxes this phone sent, on the same paper, newest nearest the slot.
    /// No feed; a long press offers SEND AGAIN, PRINT and DELETE
    /// (docs/plans/2026-12-29-forward-and-resend.md,
    /// docs/plans/2026-12-21-print-and-delete.md).
    private func sentPaper(pt: CGFloat) -> some View {
        let width = CGFloat(Self.paperDots) * pt
        return VStack(spacing: 0) {
            if machine.sent.isEmpty {
                Text("NO FAXES SENT")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(white: 0.45))
                    .padding(.bottom, 24)
                    .accessibilityIdentifier("sent-empty")
            }
            ForEach(machine.sent) { fax in
                sentRow(fax, pt: pt, width: width)
            }
        }
    }

    private func sentRow(_ fax: SentFax, pt: CGFloat, width: CGFloat) -> some View {
        let image = machine.hdImages["sent-\(fax.id)"] ?? machine.image(for: fax)
        let rows = image.map(Self.rows) ?? 0
        // Just sent: still on the roll, as a fax that prints (`faxRow`).
        let isArriving = machine.arriving == fax.id
        let visibleRows = isArriving ? min(sentRows, rows) : rows
        let tail = isArriving ? max(0, sentRows - rows) : Self.tailDots
        let shape = TornPaper(top: true, bottom: !isArriving)
        let inset = CGFloat(Self.marginDots) * pt
        // Where its print job stands, as on RECEIVED, above the TO lines (decision 2).
        let printStatus = machine.printStatus(fax)
        let printingJob = machine.isPrintingJob(fax.id)
        // In every delivery state, while what it was sent from is still here.
        let sendsAgain = machine.store.hasSentSource(fax)
        return VStack(spacing: 0) {
        piece(shape, width: width) {
            VStack(spacing: 0) {
                Palette.paper.frame(width: width, height: Self.headDots * pt)
                if let image {
                    Palette.paper
                        .frame(width: width, height: visibleRows * pt)
                        .overlay(alignment: .top) {
                            Image(uiImage: image)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .frame(width: CGFloat(Self.printDots) * pt, height: rows * pt)
                        }
                        .clipped()
                } else if !isArriving {
                    Text(fax.ref)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color(white: 0.45))
                        .frame(width: width, height: 80)
                        .background(Palette.paper)
                }
                Palette.paper.frame(width: width, height: tail * pt + (isArriving ? Self.tear : 0))
            }
        }
        .contentShape(.contextMenuPreview, shape)
        .contextMenu {
            if sendsAgain, !isArriving {
                Button("SEND AGAIN", systemImage: "arrow.clockwise") { onSendAgain(fax) }
            }
            if fax.isRendered, !printingJob, !isArriving {
                printItems { machine.sendToPrinter(fax) } to: { machine.sendToPrinter(fax, on: $0) }
            }
            if !printingJob, !isArriving {
                Button("DELETE", systemImage: "trash", role: .destructive) { machine.delete(fax) }
            }
        }
        .modifier(PieceTop(id: "sent-\(fax.id)"))
        .modifier(HDPreview(on: machine.hdPreviews) { machine.showHD(fax) })
        if let printStatus {
            Text(printStatus)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(width: width)
                .padding(.top, Self.statusGap)
                .accessibilityIdentifier("roll-print-status")
        }
        // Under the paper, not on it: who it went to and how far it got.
        if !isArriving {
        VStack(spacing: 3) {
            ForEach(Array(fax.recipients.enumerated()), id: \.offset) { _, r in
                let to = Text("TO \(r.display)").lineLimit(1)
                let status = Text(Self.status(of: r))
                    .fontWeight(r.status.step > 0 ? .medium : .semibold)
                    .accessibilityIdentifier("sent-status")
                // The status goes under a name and address too long to share
                // its line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        to
                        Spacer(minLength: 8)
                        status.lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        to.truncationMode(.middle)
                        status
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.system(size: 10, weight: .regular, design: .monospaced))
        .foregroundStyle(.secondary)
        .padding(.horizontal, inset)
        .frame(width: width, alignment: .leading)
        .padding(.top, Self.statusGap)
        }
        }
        .padding(.bottom, isArriving ? 0 : Self.tear)
        .accessibilityElement()
        .accessibilityLabel(Self.label(for: fax))
        .accessibilityActions {
            if sendsAgain { Button("SEND AGAIN") { onSendAgain(fax) } }
        }
    }

    /// PRINT, with the printer it would go to now under it, and PRINT TO,
    /// each saved printer, on or off (docs/plans/2026-12-29-print-to-menu.md).
    @ViewBuilder
    private func printItems(_ print: @escaping () -> Void, to: @escaping (UUID) -> Void) -> some View {
        if machine.printer.hasEnabled {
            Button(action: print) {
                Text("PRINT")
                Text(machine.printTarget)
                Image(systemName: "printer")
            }
        }
        if machine.offersPrintTo {
            Menu {
                ForEach(machine.printer.printers, id: \.id) { p in
                    Button { to(p.id) } label: {
                        Text(p.displayName.uppercased())
                        Text(MachineView.printToDetail(p, status: machine.printer.status(of: p.id), isDefault: machine.printer.isDefault(p.id)))
                    }
                }
            } label: {
                Label("PRINT TO…", systemImage: "printer.dotmatrix")
            }
        }
    }

    static func label(for fax: SentFax) -> String {
        var parts = ["FAX SENT", fax.ref]
        for r in fax.recipients { parts.append("TO \(r.display) \(status(of: r))") }
        return parts.joined(separator: " ")
    }

    /// DELIVERED, or PRINTED and SEEN with the time as the print lines give
    /// it (`PrintOnce.time`); the other statuses as they are.
    static func status(of r: SentRecipient, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let at = r.statusTime else { return r.status.label }
        return "\(r.status.label) \(PrintOnce.time(at, now: now, calendar: calendar, locale: locale))"
    }

    // MARK: Paper

    private func paper(pt: CGFloat) -> some View {
        let width = CGFloat(Self.paperDots) * pt
        let waiting = Set(machine.printQueue.map(\.id))
        let shown = machine.faxes.filter { !waiting.contains($0.id) }
        return VStack(spacing: 0) {
            ForEach(shown) { fax in
                faxRow(fax, pt: pt, width: width)
            }
        }
    }

    /// The paper still inside the printer: a lip above the slot that stays
    /// put while the roll scrolls. Torn where the last fax came off; while a
    /// fax prints, the fax's piece runs into it with no edge between them.
    private func lip(width: CGFloat) -> some View {
        let printing = mode == .received ? machine.printing != nil : machine.arriving != nil
        let shape = TornPaper(top: !printing, bottom: false)
        return piece(shape, width: width) {
            Palette.paper.frame(width: width, height: Self.lip)
        }
        // The lip's shadow stops at its top edge, so it never falls on the paper above.
        .mask(Rectangle().padding(.horizontal, -8).padding(.bottom, -8))
        .accessibilityHidden(true)
    }

    /// One piece of paper, with its shadow.
    private func piece(_ shape: TornPaper, width: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        content()
            .clipShape(shape)
            .background(shape.fill(Palette.paper).shadow(color: .black.opacity(0.22), radius: 3, y: 1))
    }

    /// Each fax is its own piece, torn from the one after it. The one
    /// printing is still on the roll: its piece runs down into the lip, as
    /// tall as the torn piece and the gap will be, so nothing moves when it
    /// is cut.
    @ViewBuilder
    private func faxRow(_ fax: SavedFax, pt: CGFloat, width: CGFloat) -> some View {
        let isPrinting = machine.printing?.id == fax.id
        // It prints in SD, at the length the feed was timed for.
        let image = (isPrinting ? nil : machine.hdImages[fax.id]) ?? machine.image(for: fax)
        let rows = image.map(Self.rows) ?? CGFloat(fax.height) * CGFloat(Self.printDots) / CGFloat(max(fax.width, 1))
        let visibleRows = isPrinting ? min(printedRows, rows) : rows
        let tail = isPrinting ? tailRows : Self.tailDots
        // Where its print job stands: under the paper, not on it.
        let status = isPrinting ? nil : machine.printStatus(fax)
        let shape = TornPaper(top: true, bottom: !isPrinting)
        // Not while it prints, nor for a fax kept before sources were, which
        // is only a picture.
        let forwards = !isPrinting && !machine.isPrintingJob(fax.id) && machine.store.hasSource(id: fax.id)
        VStack(spacing: 0) {
        piece(shape, width: width) {
            VStack(spacing: 0) {
                Palette.paper.frame(width: width, height: Self.headDots * pt)
                Palette.paper
                    .frame(width: width, height: visibleRows * pt)
                    .overlay(alignment: .top) {
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .frame(width: CGFloat(Self.printDots) * pt, height: rows * pt)
                        }
                    }
                    .clipped()
                Palette.paper.frame(width: width, height: tail * pt + (isPrinting ? Self.tear : 0))
            }
        }
        .contentShape(.contextMenuPreview, shape)
        .contextMenu {
            // One menu per fax: REPLY and ADD SENDER when the sender has a handle, PRINT when a printer is chosen.
            if !isPrinting, let sender = SenderActions.sender(fax.from) {
                Button("REPLY", systemImage: "arrowshape.turn.up.left") { onReply(sender.recipient) }
                Button("ADD SENDER", systemImage: "person.badge.plus") { onAddSender(sender.link) }
            }
            if forwards {
                Button("FORWARD", systemImage: "arrowshape.turn.up.right") { onForward(fax) }
            }
            if !isPrinting, !machine.isPrintingJob(fax.id) {
                printItems { machine.sendToPrinter(fax) } to: { machine.sendToPrinter(fax, on: $0) }
            }
            // Last, at once, with no confirmation; not while it prints
            // (docs/plans/2026-12-21-print-and-delete.md, decision 3).
            if !isPrinting, !machine.isPrintingJob(fax.id) {
                Button("DELETE", systemImage: "trash", role: .destructive) { machine.delete(fax) }
            }
        }
        .modifier(PieceTop(id: "fax-\(fax.id)"))
        .modifier(HDPreview(on: machine.hdPreviews && !isPrinting) { machine.showHD(fax) })
        .accessibilityElement()
        .accessibilityLabel(Self.label(for: fax))
        .modifier(SenderActions(from: isPrinting ? nil : fax.from, onReply: onReply, onAddSender: onAddSender))
        .accessibilityActions {
            if forwards { Button("FORWARD") { onForward(fax) } }
        }
        if let status {
            Text(status)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(width: width)
                .padding(.top, Self.statusGap)
                .accessibilityIdentifier("roll-print-status")
        }
        }
        // On screen with the app in front for a second: VIEWED, for the
        // sender (docs/plans/2026-12-20-viewed-printed.md, decision 3).
        .onScrollVisibilityChange(threshold: 0.25) { shown in machine.sheet(fax.id, onScreen: shown) }
        .onDisappear { machine.sheet(fax.id, onScreen: false) }
        .padding(.bottom, isPrinting ? 0 : Self.tear)
    }

    /// A picture's height in the roll's dots, whatever its resolution.
    private static func rows(_ image: UIImage) -> CGFloat {
        image.size.height * CGFloat(printDots) / max(1, image.size.width)
    }

    static func label(for fax: SavedFax) -> String {
        var parts = ["FAX"]
        if let name = fax.from?.name { parts.append("FROM \(name)") }
        if let ref = fax.ref { parts.append(ref) }
        return parts.joined(separator: " ")
    }

    // MARK: The slot

    /// The housing runs on under the bottom safe area; the buttons are
    /// centred in all of it that shows, and inset from the sides as far.
    private func slot(paperWidth: CGFloat) -> some View {
        let height = max(housingHeight, Self.slotHeight)
        let margin = (height - Self.buttonSize) / 2
        return
        ZStack(alignment: .top) {
            // Edge to edge, under any side safe area (the strip down the side
            // of a foldable's outer display); the controls stay inside it.
            Palette.housing
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
                .ignoresSafeArea(edges: [.bottom, .horizontal])
            // The tear bar: a serrated edge across the paper's path.
            TearBar()
                .fill(Color(white: 0.55))
                .frame(width: paperWidth + 16, height: 6)
                .offset(y: -3)
            HStack {
                Button(action: onCompose) {
                    slotIcon("pencil")
                }
                .accessibilityLabel("SEND A FAX")
                Spacer()
                Picker("ROLL", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                // The housing is dark in either appearance.
                .environment(\.colorScheme, .dark)
                .frame(width: 180)
                .accessibilityIdentifier("roll-mode")
                Spacer()
                Button(action: onSetup) {
                    slotIcon("gearshape")
                }
                .accessibilityLabel("FAX NUMBER")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, margin)
            .frame(height: height)
            // Across the housing's whole width, past any side safe area (the
            // status strip down a foldable's side in landscape), so the inset is
            // the same both sides and ROLL sits at the screen's centre.
            .ignoresSafeArea(edges: .horizontal)
        }
        // Top-aligned: the buttons' frame runs on below the slot, under the safe area.
        .frame(height: Self.slotHeight, alignment: .top)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height + $0.safeAreaInsets.bottom }) { housingHeight = $0 }
    }

    /// A 24-point icon in a 48-point circle, a shade lighter than the housing.
    private func slotIcon(_ name: String) -> some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .fontWeight(.regular)
            .frame(width: Self.iconSize, height: Self.iconSize)
            .foregroundStyle(Color(white: 0.6))
            .frame(width: Self.buttonSize, height: Self.buttonSize)
            .background(Circle().fill(Color(white: 0.16)))
            .contentShape(Circle())
    }

    // MARK: Feeding

    /// Feeds the fax just sent out of the slot. The line sounds; the printer does not.
    private func feedSent() async {
        guard let id = machine.arriving, let fax = machine.sent.first(where: { $0.id == id }), let image = machine.image(for: fax) else { return }
        let total = Self.rows(image) + Self.tailDots
        let start = Date()
        while !reduceMotion, !Task.isCancelled {
            let fed = CGFloat(Date().timeIntervalSince(start)) * Self.dotsPerSecond
            sentRows = min(fed, total)
            if fed >= total { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        Log.debug.info("Fed sent \(id, privacy: .public), \(Int(total)) rows")
        machine.arrived(id)
    }

    private func feed() {
        guard let fax = machine.printing else { return }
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
            machine.finishedPrinting()
        }
    }
}

// MARK: Detents

extension RollView {
    static let rollSpace = "roll"

    /// Where a scroll that would stop at `proposed` comes to rest. Each piece's
    /// top is a detent, placed half a gap below the top of the view so the torn
    /// edge shows; so is the bottom of the roll, at the slot. A rest within
    /// `capture` of a detent moves to the nearest one; any other rest stays,
    /// so a fax taller than the screen can still be read down its length.
    nonisolated static func detent(proposed: CGFloat, tops: [CGFloat], bottom: CGFloat, capture: CGFloat) -> CGFloat {
        let stops = tops.map { min(max($0 - tear / 2, 0), bottom) } + [bottom]
        guard let nearest = stops.min(by: { abs($0 - proposed) < abs($1 - proposed) }),
              abs(nearest - proposed) <= capture else { return proposed }
        return nearest
    }
}

/// The roll's detents as a scroll target behaviour (`RollView.detent`).
struct Detents: ScrollTargetBehavior {
    var tops: [CGFloat]

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let bottom = max(0, context.contentSize.height - context.containerSize.height)
        // A quarter of the view either side of a detent catches.
        let capture = context.containerSize.height / 4
        target.rect.origin.y = RollView.detent(proposed: target.rect.minY, tops: tops, bottom: bottom, capture: capture)
    }
}

/// Asks for a fax's HD drawing once any of it is on screen.
private struct HDPreview: ViewModifier {
    var on: Bool
    var draw: () -> Void
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .onChange(of: on && visible, initial: true) { _, wanted in if wanted { draw() } }
    }
}

/// Collects each piece's top, keyed by piece, in `RollView.rollSpace`.
struct PieceTops: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct PieceTop: ViewModifier {
    var id: String

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear.preference(key: PieceTops.self, value: [id: proxy.frame(in: .named(RollView.rollSpace)).minY])
            }
        }
    }
}

/// A fax whose sender has a handle offers REPLY and ADD SENDER, in its
/// long-press menu beside PRINT and to VoiceOver as actions. No `...` buttons.
struct SenderActions: ViewModifier {
    var from: Party?
    var onReply: (Recipient) -> Void
    var onAddSender: (DeepLink) -> Void

    /// A sender who can be replied to or added: one with a valid handle.
    static func sender(_ from: Party?) -> (recipient: Recipient, link: DeepLink)? {
        guard let from, let handle = from.handle.flatMap(DeepLink.normalize(handle:)) else { return nil }
        return (Recipient(person: handle, name: from.name), DeepLink(handle: handle, name: from.name))
    }

    /// The long-press menu's sender items, as accessibility actions; the menu itself is on the fax.
    func body(content: Content) -> some View {
        if let sender = Self.sender(from) {
            content
                .accessibilityAction(named: "REPLY") { onReply(sender.recipient) }
                .accessibilityAction(named: "ADD SENDER") { onAddSender(sender.link) }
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
