import SwiftUI
import UIKit

/// What another app shared: text, a link, photos.
struct SharedContent: Sendable {
    var text: String?
    var url: URL?
    var images: [UIImage] = []

    var message: String { Payload.message(text: text, url: url) }
}

/// The share extension's sheet. It asks for a recipient, a form and an RE
/// line, then sends through `Sender`. It renders nothing.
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

    init(content: SharedContent, recipient: Recipient? = nil, store: FaxStore = .shared) {
        self.content = content
        self.store = store
        self.config = store.loadConfig()
        self.recipient = recipient ?? store.recentRecipients().first
    }

    var region: String? {
        PhoneNumber.region(ofE164: config?.number) ?? PhoneNumber.localeRegion
    }

    var typesMessage: Bool { content.message.isEmpty && content.images.isEmpty }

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
                    Picker("FORM", selection: $composer.form) {
                        ForEach(FaxForm.allCases) { Text($0.label).tag($0) }
                    }
                    TextField("RE", text: $composer.re)
                        .textInputAutocapitalization(.characters)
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
                                ForEach(Array(composer.content.images.enumerated()), id: \.offset) { _, image in
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 72, height: 72)
                                        .clipped()
                                }
                            }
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
