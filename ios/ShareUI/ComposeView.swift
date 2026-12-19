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
        var image: UIImage
        var style = PhotoStyle()
    }

    init(text: String? = nil, url: URL? = nil, images: [UIImage] = []) {
        self.text = text
        self.url = url
        self.photos = images.map { Photo(image: $0) }
    }

    var images: [UIImage] { photos.map(\.image) }

    /// The most photos one fax carries: the share sheet's limit
    /// (`NSExtensionActivationSupportsImageWithMaxCount`), and the picker's.
    static let maxPhotos = 4

    var message: String { Payload.message(text: text, url: url) }
}

/// The share extension's sheet. It asks for a recipient, a form and an RE
/// line, then sends through `Sender`. It renders the cover previews only;
/// the receiving machine renders the fax.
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
    var recipient: Recipient?
    /// The device picked under MYSELF; the recipient is then this machine.
    var device: MyselfDevice?
    var form: FaxForm = .none
    var re = ""
    /// The message typed here when nothing was shared (the app's FAX sheet).
    var typed = ""
    var state: State = .editing

    let store: FaxStore
    let config: MachineConfig?
    let previews: CoverPreviews
    /// The app's printers; nil in the share extension.
    let phone: (any PhonePrinters)?

    init(content: SharedContent, recipient: Recipient? = nil, store: FaxStore = .shared, phone: (any PhonePrinters)? = nil) {
        self.content = content
        self.store = store
        self.phone = phone
        self.config = store.loadConfig()
        self.recipient = recipient ?? store.recentRecipients().first
        self.previews = CoverPreviews()
        #if DEBUG
        // FACSIMILE_FORM=stamp opens the sheet on that form; FACSIMILE_RE
        // and FACSIMILE_MESSAGE fill those fields; FACSIMILE_TO (a number)
        // and FACSIMILE_TO_NAME pick the recipient, for screenshots.
        let env = ProcessInfo.processInfo.environment
        if let form = env["FACSIMILE_FORM"].flatMap(FaxForm.init(rawValue:)) { self.form = form }
        if let to = env["FACSIMILE_TO"] { self.recipient = Recipient(name: env["FACSIMILE_TO_NAME"], number: to) }
        if let re = env["FACSIMILE_RE"] { self.re = re }
        if let message = env["FACSIMILE_MESSAGE"] { self.typed = message }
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

    /// A message is typed unless another app shared text or a link.
    var typesMessage: Bool { content.message.isEmpty }

    /// How many more photos the picker may add.
    var photosLeft: Int { max(0, SharedContent.maxPhotos - content.photos.count) }

    /// Adds photos chosen from the library, scaled as the share sheet scales them.
    func add(_ items: [PhotosPickerItem]) async {
        for item in items.prefix(photosLeft) {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = ImageScaler.thumbnail(data) else {
                    Log.share.error("Picked photo unreadable")
                    continue
                }
                content.photos.append(.init(image: image))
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

    /// Sets how the photo `id` is dithered; nothing if it has been removed.
    func setStyle(_ style: PhotoStyle, of id: SharedContent.Photo.ID) {
        guard let i = content.photos.firstIndex(where: { $0.id == id }) else { return }
        content.photos[i].style = style
    }

    var message: String { typesMessage ? typed : content.message }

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
        return r.name.map { $0.uppercased() } ?? r.displayAddress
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
        // The number dialled as it reads; a handle or an email address has no
        // number to dial and gets the handshake alone.
        let sound = FaxLineSound.shared
        sound.send(dialling: recipient.handle == nil && recipient.number.hasPrefix("+") ? PhoneNumber.display(recipient.number) : "")
        do {
            var machines: [String]?
            if case .machine(let m) = device { machines = [m.id] }
            let sent = try await Sender(config: config, store: store).send(
                to: [recipient.address], names: [recipient.name], machines: machines, form: isSelf ? .none : form,
                re: re, message: message, images: content.images, styles: content.photos.map(\.style))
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
            let html = Payload.html(form: .none, re: re, message: message, photos: content.photos.map(\.style))
            var photos: [String] = []
            for image in content.images {
                guard let jpeg = ImageScaler.jpeg(image) else { throw Sender.Failure.photoTooLarge }
                photos.append("data:image/jpeg;base64,\(jpeg.base64EncodedString())")
            }
            let id = UUID().uuidString.lowercased()
            let now = Date()
            let from = Party(name: config.name.uppercased(), number: SentStatus.mask(config.fromNumber), handle: config.fromHandle)
            let transmission = Myself.transmission(id: id, html: html, from: from, date: now, photos: photos.count)
            let result = try await FaxRenderer.shared.render(transmission: transmission, photos: photos,
                                                             dots: config.width, in: previews.window)
            let saved = try store.saveFax(id: id, png: result.png, width: result.bitmap.width, height: result.bitmap.height,
                                          ref: nil, from: from, date: ISO8601DateFormatter().string(from: now), receivedAt: now)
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

struct ComposeView: View {
    @Bindable var composer: Composer
    var onDone: () -> Void

    @State private var picking = Self.opensPicker
    @State private var listingMyself = Self.opensMyself
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var previewing: PhotoPreview.Item?
    /// `FACSIMILE_COMPOSE_PREVIEW=1` in a debug build opens the first photo's preview.
    @State private var opensPreview = Self.opensPreview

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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        picking = true
                    } label: {
                        HStack {
                            Text("TO").foregroundStyle(.secondary)
                            Spacer()
                            if let label = composer.toLabel {
                                Text(label)
                                    .lineLimit(1)
                            } else {
                                Text("CHOOSE").foregroundStyle(.tint)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    TextField("RE", text: $composer.re)
                        .textInputAutocapitalization(.characters)
                }
                if !composer.isSelf {
                    Section("FORM") {
                        CoverPager(composer: composer, previews: composer.previews)
                            .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 12, trailing: 0))
                    }
                }
                Section("MESSAGE") {
                    if composer.typesMessage {
                        TextField("MESSAGE", text: $composer.typed, axis: .vertical)
                            .lineLimit(3...10)
                    }
                    if !composer.content.message.isEmpty {
                        Text(composer.content.message)
                            .font(.footnote.monospaced())
                            .lineLimit(8)
                    }
                    if !composer.content.photos.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(alignment: .top) {
                                ForEach(Array(composer.content.photos.enumerated()), id: \.element.id) { index, photo in
                                    PhotoThumb(photo: photo, index: index) {
                                        previewing = PhotoPreview.Item(index: index, photo: photo)
                                    } onRemove: {
                                        composer.removePhoto(at: index)
                                    }
                                }
                            }
                        }
                    }
                    // The system picker runs outside the app, so it needs no
                    // photo library permission and sees only what is chosen.
                    PhotosPicker(
                        selection: $pickedPhotos,
                        maxSelectionCount: max(1, composer.photosLeft),
                        selectionBehavior: .ordered,
                        matching: .images
                    ) {
                        Text(composer.content.photos.isEmpty ? "ADD PHOTOS" : "ADD MORE PHOTOS")
                    }
                    .disabled(composer.photosLeft == 0 || composer.state == .sending)
                    .onChange(of: pickedPhotos) { _, items in
                        guard !items.isEmpty else { return }
                        Task {
                            await composer.add(items)
                            pickedPhotos = []
                        }
                    }
                }
                if composer.config?.isRegistered != true {
                    Section {
                        Text("THIS MACHINE IS NOT SET UP. OPEN FACSIMILE FIRST.")
                    }
                }
                status
            }
            .font(.body.monospaced())
            .navigationTitle("FAX")
            .navigationBarTitleDisplayMode(.inline)
            // The renderer's web view goes in this window when the sheet is
            // drawn here (MYSELF on this phone), FORM shown or not.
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
                        Button(composer.device?.isLocal == true ? "PRINT" : "SEND") { Task { await composer.send() } }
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
                PhotoPreview(item: item) { composer.setStyle($0, of: item.photo.id) }
            }
            .task {
                guard opensPreview, let first = composer.content.photos.first else { return }
                opensPreview = false
                previewing = PhotoPreview.Item(index: 0, photo: first)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch composer.state {
        case .editing:
            EmptyView()
        case .sending:
            Section { HStack { ProgressView(); Text(composer.device?.isLocal == true ? "PRINTING" : "SENDING") } }
        case .sent(let ref):
            Section { Text(ref.isEmpty ? "SENT" : "SENT. REF \(ref)") }
        case .printed(let text):
            Section { Text(text) }
        case .failed(let message):
            Section { Text(message) }
        }
    }
}

/// An attached photo in black and white, as it prints, by its method, which
/// is named under it. A tap opens it large; a long press removes it.
private struct PhotoThumb: View {
    let photo: SharedContent.Photo
    let index: Int
    let onOpen: () -> Void
    let onRemove: () -> Void
    @State private var dithered: UIImage?

    private struct Key: Hashable {
        let image: ObjectIdentifier
        let style: PhotoStyle
    }

    /// The method and an initial for each option on: "DBS +L+C+S".
    static func caption(_ style: PhotoStyle) -> String {
        let options = style.optionNames.map { "+" + $0.prefix(1) }.joined()
        return style.method.displayName + (options.isEmpty ? "" : " " + options)
    }

    /// The method and the options on, as the preview's switches name them.
    static func spoken(_ style: PhotoStyle) -> String {
        let options = [style.levels ? "AUTO LEVELS" : nil, style.contrast ? "HIGH CONTRAST" : nil,
                       style.standard ? "STANDARD MODE" : nil].compactMap { $0 }
        return ([style.method.displayName] + options).joined(separator: ", ")
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(spacing: 4) {
                Group {
                    if let dithered {
                        Image(uiImage: dithered).resizable().interpolation(.none).scaledToFill()
                    } else {
                        Color.white
                    }
                }
                .frame(width: 72, height: 72)
                .clipped()
                .border(Color.secondary.opacity(0.4), width: 0.5)
                Text(Self.caption(photo.style))
                    .font(.system(size: 8, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 72)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("REMOVE", systemImage: "trash", role: .destructive, action: onRemove)
        }
        .accessibilityLabel("PHOTO \(index + 1)")
        .accessibilityValue(Self.spoken(photo.style))
        .task(id: Key(image: ObjectIdentifier(photo.image), style: photo.style)) {
            let source = photo.image, style = photo.style
            dithered = await Task.detached(priority: .userInitiated) { Dither.image(source, style: style) }.value
        }
    }
}

/// One photo full width, dithered at the dots it prints at, each dot sharp.
/// It swipes between the methods, in `Dither.Method`'s order; the page shown
/// is the photo's method, and the switches under it are its options.
struct PhotoPreview: View {
    struct Item: Identifiable {
        let index: Int
        let photo: SharedContent.Photo
        var id: SharedContent.Photo.ID { photo.id }
    }

    let item: Item
    /// Called with the photo's new style on every swipe and toggle.
    let onChange: (PhotoStyle) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var method: Dither.Method
    @State private var levels: Bool
    @State private var contrast: Bool
    @State private var standard: Bool
    @State private var luminance: Dither.Luminance?
    /// Each method and set of options, dithered once.
    @State private var cache: [PhotoStyle: UIImage] = [:]

    init(item: Item, onChange: @escaping (PhotoStyle) -> Void) {
        self.item = item
        self.onChange = onChange
        _method = State(initialValue: item.photo.style.method)
        _levels = State(initialValue: item.photo.style.levels)
        _contrast = State(initialValue: item.photo.style.contrast)
        _standard = State(initialValue: item.photo.style.standard)
    }

    private var style: PhotoStyle { options(method) }

    /// `m` with the switches as they are.
    private func options(_ m: Dither.Method) -> PhotoStyle {
        PhotoStyle(method: m, levels: levels, contrast: contrast, standard: standard)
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
                    Toggle("STANDARD MODE", isOn: $standard)
                }
                .padding()
            }
            .navigationTitle("PHOTO \(item.index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("DONE") {
                        onChange(style)
                        dismiss()
                    }
                }
            }
            .font(.body.monospaced())
        }
        .onChange(of: style) { _, new in onChange(new) }
        .task {
            let source = item.photo.image
            luminance = await Task.detached(priority: .userInitiated) { Dither.luminance(source) }.value
        }
    }

    @ViewBuilder private func page(_ m: Dither.Method) -> some View {
        let key = options(m)
        Group {
            if let image = cache[key] {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("PHOTO \(item.index + 1) IN BLACK AND WHITE")
                    .accessibilityValue(m.displayName)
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
