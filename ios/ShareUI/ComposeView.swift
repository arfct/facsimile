import PhotosUI
import SwiftUI
import UIKit

/// What another app shared: text, a link, photos.
struct SharedContent: Sendable {
    var text: String?
    var url: URL?
    /// Each photo with how it is to be dithered; removing a photo removes
    /// its style with it.
    var photos: [Photo] = []

    struct Photo: Identifiable, Sendable {
        let id = UUID()
        /// The photo as decoded, up to `ImageScaler.sourceWidth` wide: what
        /// the crop is cut from.
        let source: UIImage
        /// The ratio and rectangle kept of `source`.
        private(set) var crop: PhotoCrop
        /// The crop of `source`, `ImageScaler.maxWidth` wide at most: what is
        /// dithered, previewed and sent.
        private(set) var image: UIImage
        var style = PhotoStyle()

        init(source: UIImage, crop: PhotoCrop = .none, style: PhotoStyle = PhotoStyle()) {
            self.source = source
            self.crop = crop
            self.image = ImageScaler.cropped(source, to: crop)
            self.style = style
        }

        /// The source's width over its height.
        var aspect: Double {
            Double(source.size.width) / max(1, Double(source.size.height))
        }

        /// Crops again; nothing is redrawn for the same crop.
        mutating func setCrop(_ new: PhotoCrop) {
            guard new != crop else { return }
            crop = new
            image = ImageScaler.cropped(source, to: new)
        }
    }

    init(text: String? = nil, url: URL? = nil, images: [UIImage] = []) {
        self.text = text
        self.url = url
        self.photos = images.map { Photo(source: $0) }
    }

    var images: [UIImage] { photos.map(\.image) }

    /// The most photos one fax carries: the share sheet's limit
    /// (`NSExtensionActivationSupportsImageWithMaxCount`), and the picker's.
    static let maxPhotos = 4
    /// The most the server takes in one fax, an attached fax's with them.
    static let maxFaxPhotos = 8

    var message: String { Payload.message(text: text, url: url) }
}

/// The compose sheet's state: a recipient, a form, an RE line, a message and
/// photos, sent through `Sender`. The sheet draws each form to type on; the
/// receiving machine renders the fax.
@MainActor
@Observable
final class Composer {
    enum State: Equatable {
        case editing
        case sending
        case sent(ref: String)
        /// Printed on this phone (MYSELF): what happened, in place of a ref.
        case printed(String)
        case failed(String)
    }

    var content: SharedContent
    /// The fax forwarded or sent again, locked. The form, message and photos
    /// are then its cover's, with `hasCover`.
    let attachment: FaxAttachment?
    /// ADD COVER was pressed. Off, what was typed is kept and not sent.
    private(set) var hasCover = false
    @ObservationIgnored private var hadCover = false
    var recipient: Recipient?
    /// The device picked under MYSELF; the recipient is then this machine.
    var device: MyselfDevice?
    var form: FaxForm = .none
    var re = ""
    /// The message, typed on the sheet. It starts as what another app shared.
    var typed = ""
    /// The check boxes ticked, by name. Each form prints those it has.
    var checks: Set<String> = []
    var state: State = .editing
    /// What is drawn on the sheet and the stickers on it.
    var marks = Marks()
    /// The sticker tapped, with REMOVE on it.
    var selected: Marks.Placed.ID?
    /// DRAW is on: a finger draws as a stylus does.
    private(set) var isDrawing = false
    private(set) var tool: Tool = .thin
    /// The pen last chosen, which DRAW opens on and a stylus draws with.
    private(set) var pen: Tool = .thin
    /// What a stroke is drawn with.
    var nib: Marks.Nib { tool.nib ?? pen.nib ?? .thin }
    /// The stickers to choose from.
    let stickers: [Sticker]
    var showsStickers: Bool { !stickers.isEmpty }
    /// The sticker drawer is open.
    var choosingSticker = false
    /// A sticker being carried from the drawer.
    var lifted: Lifted?
    /// The marks of the page shown, which know where its sheet is.
    @ObservationIgnored weak var surface: MarksSurfaceView?
    /// The middle of what each page shows of its sheet, in sheet widths.
    @ObservationIgnored var middles: [FaxForm: CGPoint] = [:]

    struct Lifted {
        let sticker: Sticker
        /// The sticker's middle on the screen.
        var at: CGPoint
        /// The same on the sheet, in sheet widths; nil when it is not over it.
        var place: CGPoint?
        /// The sheet's width, in points.
        var paper: CGFloat
    }

    enum Tool {
        case thin, thick, whiteout
        /// Not in the bar: a double tap on an Apple Pencil turns to it and back.
        case eraser

        /// Nil for the eraser.
        var nib: Marks.Nib? {
            switch self {
            case .thin: .thin
            case .thick: .thick
            case .whiteout: .whiteout
            case .eraser: nil
            }
        }

        var label: String {
            switch self {
            case .thin: "PEN 1"
            case .thick: "PEN 2"
            case .whiteout: "WHITEOUT"
            case .eraser: "ERASER"
            }
        }
    }

    let store: FaxStore
    let config: MachineConfig?
    let previews: CoverPreviews
    /// The app's printers; nil in the share extension.
    let phone: (any PhonePrinters)?
    /// The app's Live Activities for a send; nil in the share extension,
    /// which cannot start one (live-activities plan, decision 3).
    let activities: (any FaxActivityStarter)?

    init(content: SharedContent, attachment: FaxAttachment? = nil, recipient: Recipient? = nil, store: FaxStore = .shared,
         phone: (any PhonePrinters)? = nil, activities: (any FaxActivityStarter)? = nil, stickers: [Sticker] = Sticker.all) {
        self.content = content
        self.stickers = stickers
        self.attachment = attachment
        self.store = store
        self.phone = phone
        self.activities = activities
        self.config = store.loadConfig()
        // A forward's TO is chosen, never guessed.
        self.recipient = recipient ?? (attachment?.kind == .forward ? nil : store.recentRecipients().first)
        self.previews = CoverPreviews(dots: store.previewDots)
        self.typed = content.message
        #if DEBUG
        // FACSIMILE_FORM=stamp opens the sheet on that form; FACSIMILE_RE
        // and FACSIMILE_MESSAGE fill those fields; FACSIMILE_TO (a number)
        // and FACSIMILE_TO_NAME pick the recipient, for screenshots.
        let env = ProcessInfo.processInfo.environment
        if let form = env["FACSIMILE_FORM"].flatMap({ FaxForm.named($0) }) { self.form = form }
        if let to = env["FACSIMILE_TO"] { self.recipient = Recipient(name: env["FACSIMILE_TO_NAME"], number: to) }
        if let re = env["FACSIMILE_RE"] { self.re = re }
        if let message = env["FACSIMILE_MESSAGE"] { self.typed = message }
        // FACSIMILE_CHECKS=urgent,reply ticks those boxes.
        if let checks = env["FACSIMILE_CHECKS"] { self.checks = Set(checks.split(separator: ",").map(String.init)) }
        // FACSIMILE_COVER=1 presses ADD COVER.
        if env["FACSIMILE_COVER"] == "1", attachment != nil { addCover() }
        // FACSIMILE_MYSELF=screen, or a printer's or made-up machine's name,
        // picks that device under MYSELF.
        if let name = env["FACSIMILE_MYSELF"], let config {
            let printers = phone?.localPrinters ?? store.loadLocalPrinters()
            let all = Myself.groups(printers: printers, machines: Myself.debugMachines, nearby: [])
            if let d = (all.phone + all.machines).first(where: { $0.name == name.uppercased() || (name == "screen" && $0 == .onScreen) }) {
                pick(device: d, config: config)
            }
        }
        #endif
    }

    var region: String? {
        PhoneNumber.region(ofE164: config?.number) ?? PhoneNumber.localeRegion
    }

    /// ADD COVER: the form pages, on the first cover sheet the first time.
    func addCover() {
        hasCover = true
        guard !hadCover else { return }
        hadCover = true
        if form == .none, let first = FaxForm.all.first(where: { $0 != .none }) { form = first }
    }

    /// REMOVE COVER: what was typed stays, for ADD COVER again.
    func removeCover() {
        hasCover = false
        choosingSticker = false
        stopDrawing()
        selected = nil
    }

    /// There is a form to type on: always, but for an attached fax with no cover.
    var hasSheet: Bool { attachment == nil || hasCover }

    /// The form that goes: a self send has none.
    private var formSent: FaxForm { isSelf ? .none : form }

    /// No form and nothing typed, attached or drawn: no cover prints.
    var coverIsEmpty: Bool {
        formSent == .none && content.photos.isEmpty && marks.isEmpty && Payload.paragraphs(message).isEmpty
            && re.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// How many photos the sheet takes: `SharedContent.maxPhotos`, or what
    /// an attached fax and the marks, which go as one, leave of the server's
    /// limit.
    var photoLimit: Int {
        let taken = (attachment?.photos.count ?? 0) + (marks.isEmpty ? 0 : 1)
        return min(SharedContent.maxPhotos, max(0, SharedContent.maxFaxPhotos - taken))
    }

    /// The fax has a place for the marks' picture.
    var takesMarks: Bool {
        !marks.isEmpty || (attachment?.photos.count ?? 0) + content.photos.count < SharedContent.maxFaxPhotos
    }

    // MARK: Marks

    /// DRAW and its tools.
    func draw(with tool: Tool) {
        self.tool = tool
        if tool.nib?.isWhite == false { pen = tool }
        isDrawing = true
        choosingSticker = false
        selected = nil
    }

    /// DONE. A stylus draws with the pen again.
    func stopDrawing() {
        isDrawing = false
        tool = pen
    }

    /// Not when it would bring marks back with no place left for them.
    var canUndo: Bool { marks.canUndo && takesMarks }

    func undo() {
        guard canUndo else { return }
        marks.undo()
        if let selected, marks[selected] == nil { self.selected = nil }
    }

    /// Puts a sticker on the middle of what is showing, selected.
    func put(_ sticker: Sticker) {
        guard takesMarks else { return }
        selected = marks.put(sticker, at: middles[formSent] ?? CGPoint(x: 0.5, y: 0.5))
    }

    /// How far over the finger a sticker is carried, so that it is seen.
    private static let carried: CGFloat = 36

    /// Carries a sticker with the finger, at `point` on the screen and
    /// `window` in the window.
    func lift(_ sticker: Sticker, to point: CGPoint, window: CGPoint) {
        guard takesMarks, let surface else { return }
        lifted = Lifted(sticker: sticker, at: CGPoint(x: point.x, y: point.y - Self.carried),
                        place: surface.place(window: CGPoint(x: window.x, y: window.y - Self.carried)), paper: surface.paperWidth)
    }

    /// Lets the sticker go: on the sheet where it is, or back in the drawer.
    func drop() {
        defer { lifted = nil }
        guard takesMarks, let lifted, let place = lifted.place else { return }
        selected = marks.put(lifted.sticker, at: place)
    }

    func remove(sticker id: Marks.Placed.ID) {
        marks.remove(id)
        if selected == id { selected = nil }
    }

    /// How many more photos the picker may add.
    var photosLeft: Int { max(0, photoLimit - content.photos.count) }

    /// The payload and its photos, as SEND posts them and PRINT draws them.
    func outgoing() throws -> FaxContent {
        if let attachment, !hasCover || coverIsEmpty { return try attachment.content() }
        var photos = try Sender.jpegs(content.images).map { FaxSource.Photo(data: $0, type: "image/jpeg") }
        let layer = try MarksLayer.png(marks)
        if let layer { photos.append(FaxSource.Photo(data: layer, type: "image/png")) }
        let html = Payload.html(form: formSent, re: re, message: message, photos: content.photos.map(\.style),
                                checks: isSelf ? [] : checks, layer: layer != nil)
        guard let attachment else { return FaxContent(html: html, photos: photos) }
        return try attachment.content(cover: AttachedPayload.Cover(html: html, photos: photos.count), coverPhotos: photos)
    }

    /// Adds photos chosen from the library, scaled as the share sheet scales them.
    func add(_ items: [PhotosPickerItem]) async {
        for item in items.prefix(photosLeft) {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = ImageScaler.source(data) else {
                    Log.share.error("Picked photo unreadable")
                    continue
                }
                content.photos.append(.init(source: image))
            } catch {
                Log.share.error("Picked photo not loaded: \(error.localizedDescription, privacy: .public)")
            }
        }
        Log.share.info("Photos attached: \(self.content.photos.count)")
    }

    func removePhoto(at index: Int) {
        guard content.photos.indices.contains(index) else { return }
        content.photos.remove(at: index)
    }

    /// Sets how the photo `id` is cropped and returns it as it now is; nil if
    /// it has been removed.
    @discardableResult
    func setCrop(_ crop: PhotoCrop, of id: SharedContent.Photo.ID) -> SharedContent.Photo? {
        guard let i = content.photos.firstIndex(where: { $0.id == id }) else { return nil }
        content.photos[i].setCrop(crop)
        return content.photos[i]
    }

    /// Sets how the photo `id` is dithered; nothing if it has been removed.
    func setStyle(_ style: PhotoStyle, of id: SharedContent.Photo.ID) {
        guard let i = content.photos.firstIndex(where: { $0.id == id }) else { return }
        content.photos[i].style = style
    }

    var message: String { typed }

    func toggle(check name: String) {
        if checks.contains(name) { checks.remove(name) } else { checks.insert(name) }
    }

    /// To MYSELF, or another of this account's addresses: the fax prints the
    /// content alone, so no form is offered or sent.
    var isSelf: Bool {
        if device != nil { return true }
        guard let recipient, let config else { return false }
        return config.isOwn(recipient.address)
    }

    /// A recipient picked from TO; no device.
    func pick(_ r: Recipient) {
        recipient = r
        device = nil
    }

    /// A device picked under MYSELF: the fax goes to this machine's number.
    func pick(device d: MyselfDevice, config: MachineConfig) {
        recipient = Recipient(name: Recipient.myselfName, number: config.number)
        device = d
    }

    /// What the TO row reads.
    var toLabel: String? {
        if let device { return device.toLabel }
        guard let r = recipient else { return nil }
        return r.display
    }

    /// Sent or printed: DONE closes the sheet.
    var isFinished: Bool {
        switch state {
        case .sent, .printed: true
        default: false
        }
    }

    var canSend: Bool {
        recipient != nil && config?.isRegistered == true && state != .sending
    }

    func send() async {
        guard let recipient, let config else { return }
        if let device, device.isLocal {
            await printHere(on: device, config: config)
            return
        }
        state = .sending
        // A Live Activity while it sends, from the app only (decision 3).
        let activity = UUID().uuidString
        activities?.started(.send, party: FaxActivity.to(recipient.display), key: activity,
                            state: FaxActivity.dialing())
        defer {
            switch state {
            case .sent(let ref): activities?.ended(key: activity, state: FaxActivity.sent(ref: ref))
            case .failed(let message): activities?.ended(key: activity, state: FaxActivity.sendFailed(message))
            default: activities?.ended(key: activity, state: nil)
            }
        }
        // The number dialled as it reads; a handle or an email address has no
        // number to dial and gets the handshake alone.
        let sound = FaxLineSound.shared
        sound.send(dialling: recipient.handle == nil && recipient.number.hasPrefix("+") ? PhoneNumber.display(recipient.number) : "")
        do {
            var machines: [String]?
            if case .machine(let m) = device { machines = [m.id] }
            let sender = Sender(config: config, store: store)
            let content = try outgoing()
            let sent = try await sender.send(to: [recipient.address], names: [recipient.name], machines: machines,
                                             html: content.html, photos: content.photos)
            if device == nil { store.rememberRecipient(recipient) }
            state = .sent(ref: sent.ref)
        } catch where Sender.isUnverified(error) {
            sound.stop()
            Log.share.error("Send 403: unverified")
            state = .failed(Sender.unverifiedText)
        } catch let error as APIError where error.status == 404 {
            sound.stop()
            Log.share.error("Send 404: \(error.message, privacy: .public)")
            if recipient.handle != nil {
                state = .failed("NO MACHINE ANSWERS TO \(recipient.displayAddress).")
            } else {
                state = .failed("NO MACHINE HAS CLAIMED \(PhoneNumber.display(recipient.number)).")
            }
        } catch {
            sound.stop()
            Log.share.error("Send failed: \(error.localizedDescription, privacy: .public)")
            state = .failed("NOT SENT. \(error.localizedDescription.uppercased())")
        }
    }

    /// MYSELF on this phone: nothing goes to the server. The sheet is drawn
    /// here as a self send (the content alone), kept on the roll, and printed
    /// on the one printer picked; ON SCREEN keeps it on the roll only. Not
    /// kept in SENT, as it was not sent.
    private func printHere(on device: MyselfDevice, config: MachineConfig) async {
        state = .sending
        do {
            let content = try outgoing()
            let id = UUID().uuidString.lowercased()
            let now = Date()
            let from = Party(name: config.name.uppercased(), number: SentStatus.mask(config.fromNumber), handle: config.fromHandle)
            let transmission = Myself.transmission(id: id, html: content.html, from: from, date: now, photos: content.photos.count)
            let result = try await FaxRenderer.shared.render(transmission: transmission, photos: content.dataURLs,
                                                             dots: config.width, in: previews.window)
            let saved = try store.saveFax(id: id, png: result.png, width: result.bitmap.width, height: result.bitmap.height,
                                          ref: nil, from: from, date: ISO8601DateFormatter().string(from: now), receivedAt: now,
                                          source: FaxSource(transmission: transmission, photos: content.photos))
            Log.share.info("Drew \(id, privacy: .public) for MYSELF, \(saved.width)x\(saved.height)")
            if let phone {
                phone.keep(saved)
                if device != .onScreen { try await phone.printSelf(saved, on: device) }
                state = .printed("PRINTED")
            } else if case .printer(let p) = device {
                // The extension cannot reach a printer; the app prints it
                // when it next opens (`PendingPrint`).
                try store.addPendingPrint(PendingPrint(fax: id, printer: p.id))
                state = .printed("ON THE ROLL. PRINTS ON \(p.name.uppercased()) WHEN FACSIMILE OPENS.")
            } else {
                state = .printed("PRINTED")
            }
        } catch {
            Log.share.error("MYSELF print failed: \(error.localizedDescription, privacy: .public)")
            state = .failed("NOT PRINTED. \(error.localizedDescription.uppercased())")
        }
    }
}

/// What the compose sheet tells of a send, for its Live Activity. The app's
/// `LiveActivities` is one; the share extension has none.
@MainActor
protocol FaxActivityStarter: AnyObject {
    func started(_ kind: FaxActivity.Kind, party: String, key: String, state: FaxActivity.State)
    /// `state` nil: ended with nothing to show.
    func ended(key: String, state: FaxActivity.State?)
}

/// The compose sheet. The sheet being sent is the whole surface: the form
/// pages swipe sideways, and TO, RE, the check boxes and the message are
/// typed and tapped on the drawn form. Photos append under the message in
/// the dots they print in. TO stays above the pages and a bar stays under
/// them, above the keyboard when it is up; SEND is in the navigation bar,
/// which the keyboard never covers.
struct ComposeView: View {
    @Bindable var composer: Composer
    /// SEND, in the app: closes this and sends `composer`. Nil in the share
    /// extension, which has no roll to show and sends from here. PRINT on
    /// this phone stays here either way.
    var onSend: (() -> Void)?
    var onDone: () -> Void

    init(composer: Composer, onSend: (() -> Void)? = nil, onDone: @escaping () -> Void) {
        self.composer = composer
        self.onSend = onSend
        self.onDone = onDone
    }

    @State private var picking = Self.opensPicker
    @State private var listingMyself = Self.opensMyself
    @State private var pickingPhotos = false
    /// The view's height, without the keyboard's.
    @State private var height: CGFloat = 0
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var previewing: PhotoPreview.Item?
    /// The photo whose crop screen is open from the sheet's menu.
    @State private var cropping: PhotoPreview.Item?
    /// `FACSIMILE_COMPOSE_CROP=1` in a debug build opens the first photo's crop screen.
    @State private var opensCrop = Self.opensCrop
    /// `FACSIMILE_COMPOSE_PREVIEW=1` in a debug build opens the first photo's preview.
    @State private var opensPreview = Self.opensPreview
    @FocusState private var focus: ComposeField?

    /// `FACSIMILE_SHOW=picker` in a debug build opens the sheet on TO.
    private static var opensPicker: Bool {
        #if DEBUG
        ["picker", "myself"].contains(ProcessInfo.processInfo.environment["FACSIMILE_SHOW"])
        #else
        false
        #endif
    }

    /// `FACSIMILE_SHOW=myself` in a debug build opens TO on MYSELF's devices.
    private static var opensMyself: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["FACSIMILE_SHOW"] == "myself"
        #else
        false
        #endif
    }

    private static var opensPreview: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["FACSIMILE_COMPOSE_PREVIEW"] == "1"
        #else
        false
        #endif
    }

    private static var opensCrop: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["FACSIMILE_COMPOSE_CROP"] == "1"
        #else
        false
        #endif
    }

    private func open(_ index: Int, _ photo: SharedContent.Photo) {
        focus = nil
        previewing = PhotoPreview.Item(index: index, photo: photo)
    }

    private func crop(_ index: Int, _ photo: SharedContent.Photo) {
        focus = nil
        cropping = PhotoPreview.Item(index: index, photo: photo)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                toRow
                Divider()
                if composer.attachment != nil {
                    coverRow
                    Divider()
                }
                if !composer.hasSheet {
                    GeometryReader { geo in
                        AttachedSheet(previews: composer.previews, pageWidth: geo.size.width)
                    }
                } else if composer.isSelf {
                    // A self send prints the content alone: one bare sheet, no forms.
                    GeometryReader { geo in
                        SheetPage(composer: composer, previews: composer.previews, form: .none,
                                  sheet: CoverSheet(bare: composer.previews.dots),
                                  pageWidth: geo.size.width,
                                  focus: $focus, onTo: { picking = true }, onOpenPhoto: open, onCropPhoto: crop)
                    }
                    .accessibilityIdentifier("BARE SHEET")
                } else {
                    CoverPager(composer: composer, previews: composer.previews, focus: $focus,
                               onTo: { focus = nil; picking = true }, onOpenPhoto: open,
                               onCropPhoto: crop)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .onChange(of: focus) { _, new in if new != nil { composer.choosingSticker = false } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // An attached fax alone has nothing to add to: only what happened.
                if composer.hasSheet || status != nil { bar }
            }
            .task(id: composer.attachment == nil ? nil : AttachedKey(composer: composer)) {
                guard let attachment = composer.attachment else { return }
                let key = AttachedKey(composer: composer)
                await composer.previews.draw(attachment, input: key.input, isSelf: key.isSelf, covered: key.covered)
            }
            .font(.body.monospaced())
            .navigationTitle("FAX")
            .navigationBarTitleDisplayMode(.inline)
            // The renderer's web view goes in this window: for each form
            // page, and when the sheet is drawn here (MYSELF on this phone).
            .background(WindowReader { if let w = $0 { composer.previews.window = w } })
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if composer.isFinished {
                        EmptyView()
                    } else {
                        Button("CANCEL", action: onDone)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if composer.isFinished {
                        Button("DONE", action: onDone)
                    } else {
                        Button(composer.device?.isLocal == true ? "PRINT" : "SEND") {
                            focus = nil
                            composer.stopDrawing()
                            composer.choosingSticker = false
                            composer.selected = nil
                            composer.re = composer.re.uppercased()
                            if let onSend, composer.device?.isLocal != true {
                                onSend()
                            } else {
                                Task { await composer.send() }
                            }
                        }
                        .disabled(!composer.canSend)
                    }
                }
            }
            .navigationDestination(isPresented: $picking) {
                RecipientPicker(
                    region: composer.region,
                    ownNumber: composer.config?.number,
                    recents: composer.store.recentRecipients(),
                    people: composer.store.people().map(\.recipient),
                    onMyself: composer.config.map { _ in { listingMyself = true } }
                ) { r in
                    composer.pick(r)
                    picking = false
                }
                .navigationDestination(isPresented: $listingMyself) {
                    MyselfList(config: composer.config, phone: composer.phone, store: composer.store) { d in
                        guard let config = composer.config else { return }
                        composer.pick(device: d, config: config)
                        listingMyself = false
                        picking = false
                    }
                }
            }
            .sheet(item: $previewing) { item in
                PhotoPreview(item: item, dots: composer.previews.dots, onChange: { composer.setStyle($0, of: item.photo.id) },
                             onCrop: { composer.setCrop($0, of: item.photo.id) })
            }
            .background {
                // Its own view, so the two sheets are not on one.
                Color.clear.sheet(item: $cropping) { item in
                    NavigationStack {
                        PhotoCropView(photo: item.photo, onCancel: { cropping = nil }) {
                            composer.setCrop($0, of: item.photo.id)
                            cropping = nil
                        }
                    }
                    // A drag on the photo moves it, not the sheet.
                    .interactiveDismissDisabled()
                }
            }
            .onChange(of: composer.content.photos.map(CoverPreviews.PhotoKey.init)) { _, _ in
                composer.previews.keep(composer.content.photos)
            }
            .task {
                #if DEBUG
                await debugFocus()
                #endif
                guard let first = composer.content.photos.first else { return }
                if opensCrop {
                    opensCrop = false
                    cropping = PhotoPreview.Item(index: 0, photo: first)
                } else if opensPreview {
                    opensPreview = false
                    previewing = PhotoPreview.Item(index: 0, photo: first)
                }
            }
        }
        .overlay { LiftedSticker(composer: composer) }
    }

    #if DEBUG
    /// `FACSIMILE_COMPOSE_FOCUS=message` (or `re`) starts typing in that
    /// field of the page shown, so the keyboard is up for a screenshot.
    private func debugFocus() async {
        guard let name = ProcessInfo.processInfo.environment["FACSIMILE_COMPOSE_FOCUS"] else { return }
        try? await Task.sleep(for: .seconds(3))
        let form: FaxForm = composer.isSelf ? .none : composer.form
        focus = name == "re" ? .re(form) : .message(form)
    }
    #endif

    private var toRow: some View {
        Button {
            focus = nil
            picking = true
        } label: {
            HStack {
                Text("TO").foregroundStyle(.secondary)
                Spacer()
                if let label = composer.toLabel {
                    Text(label).lineLimit(1)
                } else {
                    Text("CHOOSE").foregroundStyle(.tint)
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(composer.state == .sending || composer.isFinished)
        .background(Color(.secondarySystemGroupedBackground))
    }

    /// ADD COVER or REMOVE COVER, over an attached fax.
    private var coverRow: some View {
        Button {
            focus = nil
            if composer.hasCover { composer.removeCover() } else { composer.addCover() }
        } label: {
            Text(composer.hasCover ? "REMOVE COVER" : "ADD COVER")
                .foregroundStyle(.tint)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(composer.state == .sending || composer.isFinished)
        .background(Color(.secondarySystemGroupedBackground))
    }

    /// Under the sheet, and above the keyboard: what happened, then the
    /// controls for a sheet that can be typed on.
    private var bar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status {
                HStack(spacing: 8) {
                    if composer.state == .sending { ProgressView() }
                    Text(status).font(.footnote.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if composer.hasSheet { controls }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if composer.choosingSticker, composer.hasSheet, !locked {
                // Leaves the larger part for the sheet.
                StickerDrawer(composer: composer)
                    .frame(height: min(296, height * 0.42))
                    .overlay(alignment: .top) { Divider() }
            }
        }
    }

    /// The sheet's controls, or DRAW's while it is on: on one row where they
    /// fit, and on more on a narrow phone or in large text.
    private var controls: some View {
        Group {
            if composer.isDrawing {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { tools; undo; Spacer(minLength: 0); done }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 0) { tools }
                        HStack(spacing: 0) { undo; Spacer(minLength: 0); done }
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { additions; Spacer(minLength: 0); page }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 16) { additions }
                        HStack(spacing: 16) { Spacer(minLength: 0); page }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        additions
                        HStack(spacing: 16) { Spacer(minLength: 0); page }
                    }
                }
            }
        }
        .font(.footnote.monospaced().weight(.semibold))
        // Larger, it leaves no room for the sheet.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        // The system picker runs outside the app, so it needs no
        // photo library permission and sees only what is chosen.
        .photosPicker(isPresented: $pickingPhotos, selection: $pickedPhotos, maxSelectionCount: max(1, composer.photosLeft),
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            Task {
                await composer.add(items)
                pickedPhotos = []
            }
        }
    }

    private var locked: Bool { composer.state == .sending || composer.isFinished }

    /// ADD PHOTOS, DRAW and STICKERS.
    @ViewBuilder private var additions: some View {
        Button(composer.content.photos.isEmpty ? "ADD PHOTOS" : "ADD MORE PHOTOS") { pickingPhotos = true }
            .disabled(composer.photosLeft == 0 || locked)
        Button("DRAW") {
            focus = nil
            composer.draw(with: composer.pen)
        }
        .disabled(!composer.takesMarks || locked)
        if composer.showsStickers {
            let on = composer.choosingSticker
            Button {
                focus = nil
                composer.choosingSticker.toggle()
            } label: {
                Text("STICKERS")
                    .foregroundStyle(on ? AnyShapeStyle(Color(.systemBackground)) : AnyShapeStyle(.tint))
                    .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: Capsule().inset(by: -6))
            }
            .accessibilityAddTraits(on ? .isSelected : [])
            .disabled(!composer.takesMarks || locked)
        }
    }

    /// The form shown, and HIDE KEYBOARD.
    @ViewBuilder private var page: some View {
        if !composer.isSelf {
            FormIndicator(composer: composer)
        }
        if focus != nil {
            Button { focus = nil } label: {
                Image(systemName: "keyboard.chevron.compact.down")
            }
            .font(.body)
            .accessibilityLabel("HIDE KEYBOARD")
        }
    }

    /// The pens and WHITEOUT, the one in use filled.
    @ViewBuilder private var tools: some View {
        ForEach([Composer.Tool.thin, .thick, .whiteout], id: \.self) { tool in
            let on = composer.tool == tool
            Button { composer.draw(with: tool) } label: {
                DrawIcon(kind: tool.nib.map(DrawIcon.Kind.line) ?? .symbol("eraser"))
                    .foregroundStyle(on ? AnyShapeStyle(Color(.systemBackground)) : AnyShapeStyle(.tint))
                    .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: Circle().inset(by: 3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tool.label)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    private var undo: some View {
        Button { composer.undo() } label: { DrawIcon(kind: .symbol("arrow.uturn.backward")) }
            .accessibilityLabel("UNDO")
            .disabled(!composer.canUndo)
    }

    private var done: some View {
        Button { composer.stopDrawing() } label: { DrawIcon(kind: .symbol("checkmark")) }
            .accessibilityLabel("DONE")
    }

    private var status: String? {
        if composer.config?.isRegistered != true { return "THIS MACHINE IS NOT SET UP. OPEN FACSIMILE FIRST." }
        switch composer.state {
        case .editing: return nil
        case .sending: return composer.device?.isLocal == true ? "PRINTING" : "TRANSMITTING"
        case .sent(let ref): return ref.isEmpty ? "SENT" : "SENT. REF \(ref)"
        case .printed(let text): return text
        case .failed(let message): return message
        }
    }
}

/// One photo full width, dithered at the sheet's dots.
/// It swipes between the methods, in `Dither.Method`'s order; the page shown
/// is the photo's method, and the switches under it are its options.
struct PhotoPreview: View {
    struct Item: Identifiable {
        let index: Int
        let photo: SharedContent.Photo
        var id: SharedContent.Photo.ID { photo.id }
    }

    let item: Item
    /// The dots across, as the sheet's previews (`CoverPreviews.dots`).
    let dots: Int
    /// Called with the photo's new style on every swipe and toggle.
    let onChange: (PhotoStyle) -> Void
    /// Called with the crop kept by the crop screen's DONE; returns the photo
    /// cropped, or nil if it has been removed.
    let onCrop: (PhotoCrop) -> SharedContent.Photo?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    /// The photo as last cropped here.
    @State private var photo: SharedContent.Photo
    @State private var cropping = false
    @State private var method: Dither.Method
    @State private var levels: Bool
    @State private var contrast: Bool
    @State private var luminance: Dither.Luminance?
    /// Each method and set of options, dithered once.
    @State private var cache: [PhotoStyle: UIImage] = [:]

    init(item: Item, dots: Int, onChange: @escaping (PhotoStyle) -> Void,
         onCrop: @escaping (PhotoCrop) -> SharedContent.Photo? = { _ in nil }) {
        self.item = item
        self.dots = dots
        self.onChange = onChange
        self.onCrop = onCrop
        _photo = State(initialValue: item.photo)
        _method = State(initialValue: item.photo.style.method)
        _levels = State(initialValue: item.photo.style.levels)
        _contrast = State(initialValue: item.photo.style.contrast)
    }

    private var style: PhotoStyle { options(method) }

    /// `m` with the switches as they are.
    private func options(_ m: Dither.Method) -> PhotoStyle {
        PhotoStyle(method: m, levels: levels, contrast: contrast)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $method) {
                    ForEach(Dither.Method.allCases) { m in
                        page(m).tag(m)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .accessibilityIdentifier("METHODS")
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                .background(Color.white)
                VStack(spacing: 12) {
                    Text(method.displayName)
                        .font(.headline.monospaced())
                        .accessibilityLabel("METHOD \(method.displayName)")
                    Toggle("AUTO LEVELS", isOn: $levels)
                    Toggle("HIGH CONTRAST", isOn: $contrast)
                }
                .padding()
            }
            .navigationTitle("PHOTO \(item.index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("CROP") { cropping = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("DONE") {
                        onChange(style)
                        dismiss()
                    }
                }
            }
            .navigationDestination(isPresented: $cropping) {
                PhotoCropView(photo: photo) { crop in
                    if let cropped = onCrop(crop) { photo = cropped }
                    cropping = false
                }
            }
            .font(.body.monospaced())
        }
        .onChange(of: style) { _, new in onChange(new) }
        // Dithered again from the crop whenever it changes.
        .task(id: photo.crop) {
            luminance = nil
            cache = [:]
            let source = photo.image, width = dots
            luminance = await Task.detached(priority: .userInitiated) { Dither.luminance(source, width: width) }.value
        }
    }

    @ViewBuilder private func page(_ m: Dither.Method) -> some View {
        let key = options(m)
        Group {
            if let image = cache[key] {
                GeometryReader { geo in
                    // As large as fits, centred on a whole pixel (`DotScale`).
                    let across = Int((image.size.width * image.scale).rounded())
                    let down = Int((image.size.height * image.scale).rounded())
                    let pt = DotScale.points(dots: across, rows: down, width: geo.size.width,
                                             height: geo.size.height, displayScale: displayScale)
                    let width = CGFloat(across) * pt, height = CGFloat(down) * pt
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: width, height: height)
                        .padding(.leading, DotScale.inset(centring: width, in: geo.size.width, displayScale: displayScale))
                        .padding(.top, DotScale.inset(centring: height, in: geo.size.height, displayScale: displayScale))
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                        .accessibilityElement()
                        .accessibilityLabel("PHOTO \(item.index + 1) IN BLACK AND WHITE")
                        .accessibilityValue(m.displayName)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.bottom, 40) // room for the page dots
        .task(id: luminance == nil ? nil : key) {
            guard let luminance, cache[key] == nil else { return }
            let image = await Task.detached(priority: .userInitiated) { Dither.image(luminance, style: key) }.value
            cache[key] = image
        }
    }
}

/// A button of DRAW's bar. A pen and whiteout are the line they draw, in the
/// widths they have to each other; whiteout's is an outline.
private struct DrawIcon: View {
    enum Kind {
        case line(Marks.Nib)
        case symbol(String)
    }

    let kind: Kind
    @ScaledMetric(relativeTo: .footnote) private var side: CGFloat = 44

    var body: some View {
        Group {
            switch kind {
            case .line(let nib):
                let width = CGFloat(nib.units) * side / 22
                Group {
                    if nib.isWhite {
                        Capsule().strokeBorder(lineWidth: side / 29)
                    } else {
                        Capsule()
                    }
                }
                .frame(width: side * 0.5, height: width)
                .rotationEffect(.degrees(-45))
            case .symbol(let name):
                Image(systemName: name).font(.system(size: side * 0.41))
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
    }
}
