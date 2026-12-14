import PhotosUI
import SwiftUI
import UIKit

/// What another app shared: text, a link, photos.
struct SharedContent: Sendable {
    var text: String?
    var url: URL?
    var images: [UIImage] = []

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
        case failed(String)
    }

    var content: SharedContent
    var recipient: Recipient?
    var form: FaxForm = .none
    var re = ""
    /// The message typed here when nothing was shared (the app's FAX sheet).
    var typed = ""
    var state: State = .editing

    let store: FaxStore
    let config: MachineConfig?
    let previews: CoverPreviews

    init(content: SharedContent, recipient: Recipient? = nil, store: FaxStore = .shared) {
        self.content = content
        self.store = store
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
        #endif
    }

    var region: String? {
        PhoneNumber.region(ofE164: config?.number) ?? PhoneNumber.localeRegion
    }

    /// A message is typed unless another app shared text or a link.
    var typesMessage: Bool { content.message.isEmpty }

    /// How many more photos the picker may add.
    var photosLeft: Int { max(0, SharedContent.maxPhotos - content.images.count) }

    /// Adds photos chosen from the library, scaled as the share sheet scales them.
    func add(_ items: [PhotosPickerItem]) async {
        for item in items.prefix(photosLeft) {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = ImageScaler.thumbnail(data) else {
                    Log.share.error("Picked photo unreadable")
                    continue
                }
                content.images.append(image)
            } catch {
                Log.share.error("Picked photo not loaded: \(error.localizedDescription, privacy: .public)")
            }
        }
        Log.share.info("Photos attached: \(self.content.images.count)")
    }

    func removePhoto(at index: Int) {
        guard content.images.indices.contains(index) else { return }
        content.images.remove(at: index)
    }

    var message: String { typesMessage ? typed : content.message }

    var canSend: Bool {
        recipient != nil && config?.isRegistered == true && state != .sending
    }

    func send() async {
        guard let recipient, let config else { return }
        state = .sending
        do {
            let sent = try await Sender(config: config, store: store).send(
                to: [recipient.address], names: [recipient.name], form: form, re: re, message: message, images: content.images)
            store.rememberRecipient(recipient)
            state = .sent(ref: sent.ref)
        } catch where Sender.isUnverified(error) {
            Log.share.error("Send 403: unverified")
            state = .failed(Sender.unverifiedText)
        } catch let error as APIError where error.status == 404 {
            Log.share.error("Send 404: \(error.message, privacy: .public)")
            if recipient.handle != nil {
                state = .failed("NO MACHINE ANSWERS TO \(recipient.displayAddress).")
            } else {
                state = .failed("NO MACHINE HAS CLAIMED \(PhoneNumber.display(recipient.number)).")
            }
        } catch {
            Log.share.error("Send failed: \(error.localizedDescription, privacy: .public)")
            state = .failed("NOT SENT. \(error.localizedDescription.uppercased())")
        }
    }
}

struct ComposeView: View {
    @Bindable var composer: Composer
    var onDone: () -> Void

    @State private var picking = Self.opensPicker
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var previewing: PhotoPreview.Item?

    /// `FACSIMILE_SHOW=picker` in a debug build opens the sheet on TO.
    private static var opensPicker: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["FACSIMILE_SHOW"] == "picker"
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
                            if let r = composer.recipient {
                                Text(r.name.map { $0.uppercased() } ?? r.displayAddress)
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
                Section("FORM") {
                    CoverPager(composer: composer, previews: composer.previews)
                        .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 12, trailing: 0))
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
                    if !composer.content.images.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(Array(composer.content.images.enumerated()), id: \.offset) { index, image in
                                    PhotoThumb(image: image, index: index) {
                                        previewing = PhotoPreview.Item(index: index, image: image)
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
                        Text(composer.content.images.isEmpty ? "ADD PHOTOS" : "ADD MORE PHOTOS")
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .sent = composer.state {
                        EmptyView()
                    } else {
                        Button("CANCEL", action: onDone)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if case .sent = composer.state {
                        Button("DONE", action: onDone)
                    } else {
                        Button("SEND") { Task { await composer.send() } }
                            .disabled(!composer.canSend)
                    }
                }
            }
            .navigationDestination(isPresented: $picking) {
                RecipientPicker(
                    region: composer.region,
                    ownNumber: composer.config?.number,
                    recents: composer.store.recentRecipients(),
                    people: composer.store.people().map(\.recipient)
                ) { r in
                    composer.recipient = r
                    picking = false
                }
            }
            .sheet(item: $previewing) { PhotoPreview(item: $0) }
        }
    }

    @ViewBuilder private var status: some View {
        switch composer.state {
        case .editing:
            EmptyView()
        case .sending:
            Section { HStack { ProgressView(); Text("SENDING") } }
        case .sent(let ref):
            Section { Text(ref.isEmpty ? "SENT" : "SENT. REF \(ref)") }
        case .failed(let message):
            Section { Text(message) }
        }
    }
}

/// An attached photo in black and white, as it prints. A tap opens it large;
/// a long press removes it.
private struct PhotoThumb: View {
    let image: UIImage
    let index: Int
    let onOpen: () -> Void
    let onRemove: () -> Void
    @State private var dithered: UIImage?

    var body: some View {
        Button(action: onOpen) {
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
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("REMOVE", systemImage: "trash", role: .destructive, action: onRemove)
        }
        .accessibilityLabel("PHOTO \(index + 1)")
        .task(id: ObjectIdentifier(image)) {
            let source = image
            dithered = await Task.detached(priority: .userInitiated) { Dither.atkinson(source) }.value
        }
    }
}

/// One photo full width, dithered at the dots it prints at, each dot sharp.
struct PhotoPreview: View {
    struct Item: Identifiable {
        let index: Int
        let image: UIImage
        var id: Int { index }
    }

    let item: Item
    @Environment(\.dismiss) private var dismiss
    @State private var dithered: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                if let dithered {
                    Image(uiImage: dithered)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("PHOTO \(item.index + 1) IN BLACK AND WHITE")
                } else {
                    ProgressView().padding()
                }
            }
            .background(Color.white)
            .navigationTitle("PHOTO \(item.index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("DONE") { dismiss() } }
            }
            .font(.body.monospaced())
        }
        .task {
            let source = item.image
            dithered = await Task.detached(priority: .userInitiated) { Dither.atkinson(source) }.value
        }
    }
}
