import SwiftUI
import UIKit

/// What a form page is drawn from: the recipient, this machine and the check
/// boxes ticked, as the server would put them in the transmission. The RE
/// line, the message and the photos are not here: the compose sheet sets
/// them itself, over and inside the drawn form, so typing redraws nothing.
struct CoverInput: Equatable, Sendable {
    var toName: String?
    var toNumber: String?
    var fromName: String?
    var fromNumber: String?
    var fromHandle: String?
    var checks: Set<String>
    /// The fax's pages: the cover, and those of a fax attached under it.
    var pages = 1

    @MainActor
    init(composer: Composer) {
        if composer.hasCover, let attachment = composer.attachment { pages += attachment.pages }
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
        checks = composer.checks
    }

    init(toName: String? = nil, toNumber: String? = nil, fromName: String? = nil, fromNumber: String? = nil,
         fromHandle: String? = nil, checks: Set<String> = []) {
        self.toName = toName
        self.toNumber = toNumber
        self.fromName = fromName
        self.fromNumber = fromNumber
        self.fromHandle = fromHandle
        self.checks = checks
    }

    /// What `form`'s page depends on: the check boxes of other forms do not
    /// redraw it.
    func narrowed(to form: FaxForm) -> CoverInput {
        var copy = self
        copy.checks = checks.intersection(form.checks)
        return copy
    }

    /// Stands for the RE line while the form is drawn, so the form keeps its
    /// RE row and leaves the value blank for the field.
    static let blankRE = Payload.blank

    /// The payload the page is drawn from: the form, its ticked check boxes,
    /// a blank RE line where the form prints one, and a blank message. STANDARD
    /// sets its MESSAGE label on the message's first line, so with no line at
    /// all the message would be drawn lower than it prints.
    func html(form: FaxForm) -> String {
        Payload.html(form: form, re: form != .none && form.printsRE ? Self.blankRE : nil, message: form == .none ? nil : Payload.blank, photos: [], checks: checks)
    }

    /// The transmission `render()` takes, for `form`. The ref is empty: the
    /// server gives one only when the fax is sent.
    func transmission(form: FaxForm, date: Date) -> [String: Any] {
        var t = transmission(html: html(form: form), photos: 0, date: date)
        // The renderer counts them itself when the attached fax is in the
        // payload; the cover is drawn without it.
        if pages > 1 { t["pages"] = pages }
        return t
    }

    /// The same for a payload already made. `isSelf` draws the content alone.
    func transmission(html: String, photos: Int, isSelf: Bool = false, date: Date) -> [String: Any] {
        func party(_ name: String?, _ number: String?, _ handle: String? = nil) -> [String: Any] {
            var o: [String: Any] = [:]
            if let name { o["name"] = name }
            if let number { o["number"] = number }
            if let handle { o["handle"] = handle }
            return o
        }
        var t: [String: Any] = [
            "id": "preview",
            "ref": "",
            "from": party(fromName, fromNumber, fromHandle),
            "to": party(toName, toNumber),
            "date": ISO8601DateFormatter().string(from: date),
            "html": html,
            "photos": photos,
        ]
        if isSelf { t["self"] = true }
        return t
    }
}

/// A drawn form, cut at its message: what prints above the message, what
/// prints under it, what prints beside its first line (a label), and one row
/// of dots from beside the message (a box's side borders) to draw behind the
/// typed message as it grows.
struct CoverSheet {
    var fields: SheetFields
    var top: UIImage?
    var bottom: UIImage?
    var fill: UIImage?
    var beside: UIImage?

    init(fields: SheetFields, bitmap: Threshold.Bitmap) {
        self.fields = fields
        let width = bitmap.width, height = bitmap.height
        guard let image = Threshold.cgImage(bitmap) else { return }
        func rows(_ from: Int, _ to: Int) -> UIImage? {
            let a = min(max(0, from), height), b = min(max(a, to), height)
            guard b > a, let cut = image.cropping(to: CGRect(x: 0, y: a, width: width, height: b - a)) else { return nil }
            return UIImage(cgImage: cut)
        }
        let cut = Int(fields.cut.rounded())
        top = rows(0, cut)
        beside = rows(cut, Int((fields.message?.box.maxY ?? 0).rounded()))
        bottom = rows(Int((fields.message?.box.maxY ?? fields.height).rounded()), height)
        if let row = fields.fillRow(pixels: bitmap.pixels, width: width, height: height),
           let image = Threshold.cgImage(Threshold.Bitmap(width: width, height: 1, pixels: row)) {
            fill = UIImage(cgImage: image)
        }
    }

    /// The bare sheet of a self send: white paper, the content alone.
    init(bare dots: Int) {
        fields = .bare(dots: dots)
        top = nil
        bottom = nil
        fill = nil
        beside = nil
    }
}

/// The form pages of one compose sheet. Only the forms asked for (the page
/// shown and its neighbours) are drawn, one at a time, the page shown first,
/// with the app's `FaxRenderer` and the bundled renderer page; others are
/// dropped, so a share extension holds at most a few small bitmaps. It also
/// keeps each attached photo's dots, dithered once for every page.
@MainActor
@Observable
final class CoverPreviews {
    /// Each drawn form, 1-bit, one pixel per dot.
    private(set) var sheets: [FaxForm: CoverSheet] = [:]
    private(set) var failed: Set<FaxForm> = []
    /// Each photo as it prints, by the photo and its style.
    private(set) var dithered: [PhotoKey: UIImage] = [:]
    /// The attached fax as it prints, one pixel per dot; nil until drawn.
    private(set) var attached: UIImage?
    /// Why it is not drawn.
    private(set) var attachedProblem: String?

    /// The photo, its crop and its style: an image's address can be reused
    /// once a crop replaces it, so the image itself is not the key.
    struct PhotoKey: Hashable {
        let photo: SharedContent.Photo.ID
        let crop: PhotoCrop
        let style: PhotoStyle

        init(_ photo: SharedContent.Photo) {
            self.photo = photo.id
            self.crop = photo.crop
            self.style = photo.style
        }
    }

    @ObservationIgnored private var drawnFrom: [FaxForm: CoverInput] = [:]
    @ObservationIgnored private var input: CoverInput?
    @ObservationIgnored private var wanted: [FaxForm] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var dithering: Set<PhotoKey> = []
    @ObservationIgnored let date = Date()
    /// The window the renderer's web view is put in, behind the sheet.
    @ObservationIgnored weak var window: UIWindow?

    /// The dots across every page and photo: SD, or HD with HD PREVIEWS on,
    /// taken when the sheet opens (`PreviewDots`).
    let dots: Int
    /// How many pages either side of the one shown are drawn ahead.
    static let reach = 1

    init(dots: Int = PreviewDots.sd) {
        self.dots = dots
    }

    /// The forms within reach of `current`, `current` first.
    static func near(_ current: FaxForm, in all: [FaxForm] = FaxForm.all) -> [FaxForm] {
        let i = all.firstIndex(of: current) ?? 0
        var order = [current]
        for d in 1...max(1, reach) {
            if i + d < all.count { order.append(all[i + d]) }
            if i - d >= 0 { order.append(all[i - d]) }
        }
        return order
    }

    /// Asks for `current` and its neighbours to be drawn from `input`.
    func show(_ current: FaxForm, input: CoverInput) {
        let order = Self.near(current)
        wanted = order
        self.input = input
        // Forget what is out of reach.
        for f in sheets.keys where !order.contains(f) { sheets[f] = nil; drawnFrom[f] = nil }
        failed.subtract(failed.filter { !order.contains($0) })
        pump()
    }

    private func next() -> FaxForm? {
        guard let input else { return nil }
        return wanted.first { drawnFrom[$0] != input.narrowed(to: $0) }
    }

    private func pump() {
        guard !running else { return }
        running = true
        Task { [weak self] in
            while let self, let form = self.next(), let input = self.input {
                await self.draw(form, input: input.narrowed(to: form))
            }
            self?.running = false
        }
    }

    /// The extension has no app window to lend; wait for the sheet's own.
    private func waitForWindow() async {
        var tries = 0
        while window == nil && FaxRenderer.windowProvider == nil && tries < 50 {
            try? await Task.sleep(for: .milliseconds(100))
            tries += 1
        }
    }

    /// Draws the attached fax as it prints if sent now. A drawing for a TO
    /// since changed is dropped: its task is cancelled. `covered`, it is
    /// drawn under a cover of one word, which is then cut off: the cover's
    /// own words change nothing under it, and typing redraws nothing.
    func draw(_ attachment: FaxAttachment, input: CoverInput, isSelf: Bool, covered: Bool = false) async {
        await waitForWindow()
        do {
            let cover = covered ? AttachedPayload.Cover(html: "<article><p>COVER</p></article>", photos: 0) : nil
            let content = try attachment.content(cover: cover)
            let result = try await FaxRenderer.shared.render(
                transmission: input.transmission(html: content.html, photos: content.photos.count, isSelf: isSelf, date: date),
                photos: content.dataURLs, dots: dots, in: window, fields: covered)
            guard !Task.isCancelled else { return }
            var image = Threshold.cgImage(result.bitmap)
            if covered {
                // The fields are the first sheet's: its height is the cover's.
                let top = Int((result.fields?.height ?? 0).rounded())
                image = image?.cropping(to: CGRect(x: 0, y: top, width: result.bitmap.width, height: result.bitmap.height - top))
            }
            attached = image.map { UIImage(cgImage: $0) }
            attachedProblem = attached == nil ? "FAX NOT DRAWN" : nil
        } catch {
            guard !Task.isCancelled else { return }
            Log.share.error("Attached fax not drawn: \(error.localizedDescription, privacy: .public)")
            attached = nil
            attachedProblem = (error as? AttachedPayload.Failure)?.errorDescription ?? "FAX NOT DRAWN"
        }
    }

    private func draw(_ form: FaxForm, input: CoverInput) async {
        await waitForWindow()
        do {
            let result = try await FaxRenderer.shared.render(
                transmission: input.transmission(form: form, date: date), photos: [], dots: dots,
                in: window, fields: true)
            drawnFrom[form] = input
            guard let fields = result.fields else {
                Log.share.error("Page of \(form.id, privacy: .public) has no fields")
                failed.insert(form)
                return
            }
            failed.remove(form)
            guard wanted.contains(form) else { return }
            sheets[form] = CoverSheet(fields: fields, bitmap: result.bitmap)
        } catch {
            Log.share.error("Page of \(form.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            drawnFrom[form] = input
            failed.insert(form)
        }
    }

    /// The photo's dots, or nil while it is being dithered.
    func dots(of photo: SharedContent.Photo) -> UIImage? {
        let key = PhotoKey(photo)
        if let done = dithered[key] { return done }
        guard !dithering.contains(key) else { return nil }
        dithering.insert(key)
        let source = photo.image, style = photo.style, width = dots
        Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { Dither.image(source, style: style, width: width) }.value
            guard let self else { return }
            self.dithering.remove(key)
            if let image { self.dithered[key] = image }
        }
        return nil
    }

    /// Drops the dots of photos no longer attached, recropped or restyled.
    func keep(_ photos: [SharedContent.Photo]) {
        let live = Set(photos.map { PhotoKey($0) })
        for key in dithered.keys where !live.contains(key) { dithered[key] = nil }
    }
}

/// The form pager, and the compose surface: one page per cover sheet, swiped
/// sideways; the page shown is the form sent. Each page is the whole sheet
/// with its fields in it, scrolled on its own; what is typed and attached is
/// the same on every page.
struct CoverPager: View {
    @Bindable var composer: Composer
    var previews: CoverPreviews
    var focus: FocusState<ComposeField?>.Binding
    var onTo: () -> Void
    var onOpenPhoto: (Int, SharedContent.Photo) -> Void
    var onCropPhoto: (Int, SharedContent.Photo) -> Void

    @State private var position: ScrollPosition
    /// How far the pages are pushed sideways, a debug build's mid-swipe.
    @State private var held: CGFloat = 0

    init(composer: Composer, previews: CoverPreviews, focus: FocusState<ComposeField?>.Binding,
         onTo: @escaping () -> Void, onOpenPhoto: @escaping (Int, SharedContent.Photo) -> Void,
         onCropPhoto: @escaping (Int, SharedContent.Photo) -> Void) {
        self.composer = composer
        self.previews = previews
        self.focus = focus
        self.onTo = onTo
        self.onOpenPhoto = onOpenPhoto
        self.onCropPhoto = onCropPhoto
        _position = State(initialValue: ScrollPosition(id: composer.form))
    }

    /// The pages, in picker order, read once from the active manifest.
    private let forms = FaxForm.all

    var body: some View {
        let input = CoverInput(composer: composer)
        GeometryReader { geo in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(forms) { form in
                        SheetPage(composer: composer, previews: previews, form: form, sheet: previews.sheets[form],
                                  failed: previews.failed.contains(form), pageWidth: geo.size.width,
                                  focus: focus, onTo: onTo, onOpenPhoto: onOpenPhoto, onCropPhoto: onCropPhoto)
                            .frame(width: geo.size.width, height: geo.size.height)
                            // The scroll view runs under a safe area at the
                            // side (iPhone Duo's cameras) and turns by its own
                            // width: a page is as wide, its sheet beside it.
                            .padding(.leading, geo.safeAreaInsets.leading)
                            .padding(.trailing, geo.safeAreaInsets.trailing)
                            .background(Color(.systemGroupedBackground))
                            .id(form)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("FORM \(form.label)")
                    }
                }
                .scrollTargetLayout()
                .offset(x: -held * geo.size.width)
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .ignoresSafeArea(.container, edges: .horizontal)
        }
        .accessibilityIdentifier("FORMS")
        .onChange(of: position.viewID(type: FaxForm.self)) { _, id in
            guard let id, id != composer.form else { return }
            composer.form = id
        }
        .onChange(of: input) { _, input in previews.show(composer.form, input: input) }
        .onChange(of: composer.form) { _, form in
            // The field being typed in is on the page left behind.
            focus.wrappedValue = nil
            previews.show(form, input: input)
            if position.viewID(type: FaxForm.self) != form {
                withAnimation { position.scrollTo(id: form) }
            }
        }
        .onAppear { previews.show(composer.form, input: input) }
        // A fax opened again is on the first page, whatever its form, unless
        // it is told once more after the pages are laid out.
        .task { position.scrollTo(id: composer.form) }
        #if DEBUG
        .task { await debugSwipe() }
        #endif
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

/// A dot per form, the one shown filled, after the form's name; a tap on a
/// dot goes to its page.
struct FormIndicator: View {
    @Bindable var composer: Composer
    private let forms = FaxForm.all

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(composer.form.label)
                .font(.caption2.monospaced().weight(.semibold))
                .lineLimit(1)
                .accessibilityLabel("FORM \(composer.form.label)")
            HStack(spacing: 6) {
                ForEach(forms) { form in
                    Circle()
                        .fill(form == composer.form ? Color.primary : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)
                        .contentShape(Rectangle().inset(by: -5))
                        .onTapGesture { composer.form = form }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("PAGE \((forms.firstIndex(of: composer.form) ?? 0) + 1) OF \(forms.count)")
        }
    }
}

/// Hands its window to `found` once it is in one.
struct WindowReader: UIViewRepresentable {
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
