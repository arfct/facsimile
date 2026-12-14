import SwiftUI
import UIKit

/// What a cover preview is drawn from: the compose sheet's fields and this
/// machine, as the server would put them in the transmission.
struct CoverInput: Equatable, Sendable {
    var toName: String?
    var toNumber: String?
    var fromName: String?
    var fromNumber: String?
    var fromHandle: String?
    var re: String
    var message: String
    var photoCount: Int
    /// The photos attached, by identity, so a photo swapped for another redraws.
    var photoIDs: [ObjectIdentifier]
    /// Each photo's dithering, so the cover preview prints it as the fax will.
    var styles: [PhotoStyle]

    @MainActor
    init(composer: Composer) {
        if let r = composer.recipient {
            toName = r.name?.uppercased()
            toNumber = r.handle != nil ? r.address.uppercased() : SentStatus.mask(r.number)
        }
        if let c = composer.config {
            fromName = c.name.uppercased()
            // Faxes go out from the account's default.
            fromNumber = SentStatus.mask(c.fromNumber)
            fromHandle = c.fromHandle
        }
        re = composer.re
        message = composer.message
        photoCount = composer.content.images.count
        photoIDs = composer.content.images.map(ObjectIdentifier.init)
        styles = composer.content.photos.map(\.style)
    }

    /// The transmission `render()` takes, for `form`. The ref is empty: the
    /// server gives one only when the fax is sent.
    func transmission(form: FaxForm, date: Date) -> [String: Any] {
        func party(_ name: String?, _ number: String?, _ handle: String? = nil) -> [String: Any] {
            var o: [String: Any] = [:]
            if let name { o["name"] = name }
            if let number { o["number"] = number }
            if let handle { o["handle"] = handle }
            return o
        }
        return [
            "id": "preview",
            "ref": "",
            "from": party(fromName, fromNumber, fromHandle),
            "to": party(toName, toNumber),
            "date": ISO8601DateFormatter().string(from: date),
            "html": Payload.html(form: form, re: re, message: message, photos: styles),
            "photos": photoCount,
        ]
    }
}

/// The cover previews of one compose sheet. Only the forms asked for (the
/// page shown and its neighbours) are drawn, one at a time, the page shown
/// first, with the app's `FaxRenderer` and the bundled renderer page; others
/// are dropped, so a share extension holds at most a few small bitmaps.
@MainActor
@Observable
final class CoverPreviews {
    /// The sheet for each drawn form, 1-bit, one pixel per dot.
    private(set) var images: [FaxForm: UIImage] = [:]
    private(set) var failed: Set<FaxForm> = []

    @ObservationIgnored private var drawnFrom: [FaxForm: CoverInput] = [:]
    @ObservationIgnored private var input: CoverInput?
    @ObservationIgnored private var wanted: [FaxForm] = []
    @ObservationIgnored private var running = false
    /// The attached photos as the renderer takes them, JPEG data URLs as the
    /// sender scales them, kept with the image so an identity is not reused.
    @ObservationIgnored private var encoded: [(image: UIImage, url: String)] = []
    @ObservationIgnored private var attached: [UIImage] = []
    @ObservationIgnored private let date = Date()
    /// The window the renderer's web view is put in, behind the sheet.
    @ObservationIgnored weak var window: UIWindow?

    static let dots = 384
    /// How many pages either side of the one shown are drawn ahead.
    static let reach = 1

    init() {}

    /// Asks for `current` and its neighbours to be drawn from `input`, with
    /// the photos attached (the transmission draws them after the cover).
    func show(_ current: FaxForm, input: CoverInput, photos: [UIImage]) {
        attached = photos
        let all = FaxForm.allCases
        let i = all.firstIndex(of: current) ?? 0
        var order = [current]
        for d in 1...Self.reach {
            if i + d < all.count { order.append(all[i + d]) }
            if i - d >= 0 { order.append(all[i - d]) }
        }
        wanted = order
        self.input = input
        // Forget what is out of reach.
        for f in images.keys where !order.contains(f) { images[f] = nil; drawnFrom[f] = nil }
        failed.subtract(failed.filter { !order.contains($0) })
        pump()
    }

    private func next() -> FaxForm? {
        guard let input else { return nil }
        return wanted.first { drawnFrom[$0] != input }
    }

    private func pump() {
        guard !running else { return }
        running = true
        Task { [weak self] in
            while let self, let form = self.next(), let input = self.input {
                await self.draw(form, input: input)
            }
            self?.running = false
        }
    }

    private func photoURLs() -> [String] {
        encoded = attached.map { image in
            if let done = encoded.first(where: { $0.image === image }) { return done }
            let url = ImageScaler.jpeg(image).map { "data:image/jpeg;base64,\($0.base64EncodedString())" } ?? ""
            return (image, url)
        }
        return encoded.map(\.url).filter { !$0.isEmpty }
    }

    private func draw(_ form: FaxForm, input: CoverInput) async {
        // The extension has no app window to lend; wait for the sheet's own.
        var tries = 0
        while window == nil && FaxRenderer.windowProvider == nil && tries < 50 {
            try? await Task.sleep(for: .milliseconds(100))
            tries += 1
        }
        do {
            let result = try await FaxRenderer.shared.render(
                transmission: input.transmission(form: form, date: date), photos: photoURLs(), dots: Self.dots,
                in: window)
            drawnFrom[form] = input
            failed.remove(form)
            guard wanted.contains(form), let image = UIImage(data: result.png) else { return }
            images[form] = image
        } catch {
            Log.share.error("Preview of \(form.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            drawnFrom[form] = input
            failed.insert(form)
        }
    }
}

/// The FORM pager: one page per cover sheet, swiped sideways; the page shown
/// is the form sent. Each page is the sheet as it will print, drawn at 384
/// dots and scaled to the page's width without smoothing, scrolled down for
/// a tall sheet, with the form's name under it.
struct CoverPager: View {
    @Bindable var composer: Composer
    var previews: CoverPreviews

    @State private var position: ScrollPosition
    @State private var pageWidth: CGFloat = 0
    /// How far the pages are pushed sideways, a debug build's mid-swipe.
    @State private var held: CGFloat = 0

    static let sheetHeight: CGFloat = 420

    init(composer: Composer, previews: CoverPreviews) {
        self.composer = composer
        self.previews = previews
        _position = State(initialValue: ScrollPosition(id: composer.form))
    }

    var body: some View {
        let input = CoverInput(composer: composer)
        VStack(spacing: 10) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(FaxForm.allCases) { form in
                        page(form)
                            .containerRelativeFrame(.horizontal)
                            .id(form)
                    }
                }
                .scrollTargetLayout()
                .offset(x: -held * pageWidth)
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.containerSize.width }) { _, width in
                pageWidth = width
            }
            .frame(height: Self.sheetHeight + 34)
            .onChange(of: position.viewID(type: FaxForm.self)) { _, id in
                guard let id, id != composer.form else { return }
                composer.form = id
            }
            indicator
        }
        .background(WindowReader { previews.window = $0 })
        // Typing redraws after a pause; the page shown is drawn at once.
        .task(id: input) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            previews.show(composer.form, input: input, photos: composer.content.images)
        }
        .onChange(of: composer.form) { _, form in
            previews.show(form, input: input, photos: composer.content.images)
            if position.viewID(type: FaxForm.self) != form {
                withAnimation { position.scrollTo(id: form) }
            }
        }
        .onAppear { previews.show(composer.form, input: input, photos: composer.content.images) }
        #if DEBUG
        .task { await debugSwipe() }
        #endif
    }

    private func page(_ form: FaxForm) -> some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let width = geo.size.width
                ScrollView(.vertical) {
                    sheet(form, width: width)
                }
                .scrollIndicators(.hidden)
                .background(Color.white)
                .clipShape(Rectangle())
                .overlay(Rectangle().stroke(Color.black.opacity(0.15), lineWidth: 0.5))
            }
            .frame(height: Self.sheetHeight)
            .padding(.horizontal, 24)
            Text(form.label)
                .font(.footnote.monospaced().weight(.semibold))
                .lineLimit(1)
                .frame(height: 18)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("FORM \(form.label)")
    }

    @ViewBuilder private func sheet(_ form: FaxForm, width: CGFloat) -> some View {
        if let image = previews.images[form] {
            Image(uiImage: image)
                .resizable()
                .interpolation(.none)
                .frame(width: width, height: width * image.size.height / max(1, image.size.width))
        } else if previews.failed.contains(form) {
            Text("NO PREVIEW")
                .font(.footnote.monospaced())
                .foregroundStyle(.black)
                .frame(width: width, height: CoverPager.sheetHeight)
        } else {
            ProgressView()
                .tint(.black)
                .frame(width: width, height: CoverPager.sheetHeight)
        }
    }

    /// A dot per form, the one shown filled; a tap on a dot goes to its page.
    private var indicator: some View {
        HStack(spacing: 7) {
            ForEach(FaxForm.allCases) { form in
                Circle()
                    .fill(form == composer.form ? Color.primary : Color.secondary.opacity(0.35))
                    .frame(width: 7, height: 7)
                    .contentShape(Rectangle().inset(by: -4))
                    .onTapGesture { composer.form = form }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("PAGE \((FaxForm.allCases.firstIndex(of: composer.form) ?? 0) + 1) OF \(FaxForm.allCases.count)")
    }

    #if DEBUG
    /// `FACSIMILE_FORM_SWIPE=0.5` leaves the pager that far towards the next
    /// page, as if held mid-swipe, for a screenshot. A paging scroll view
    /// snaps any offset set from code, so the pages are pushed instead; the
    /// next page is drawn ahead (`CoverPreviews.reach`) as for a real swipe.
    private func debugSwipe() async {
        guard let fraction = ProcessInfo.processInfo.environment["FACSIMILE_FORM_SWIPE"].flatMap(Double.init) else { return }
        try? await Task.sleep(for: .seconds(2.5))
        held = CGFloat(min(max(fraction, -0.5), 0.5))
    }
    #endif
}

/// Hands its window to `found` once it is in one.
private struct WindowReader: UIViewRepresentable {
    var found: (UIWindow?) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.found = found
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.found = found }

    final class Probe: UIView {
        var found: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { found?(window) }
        }
    }
}
