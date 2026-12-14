import SwiftUI

/// Setup's E-reader page: puts the Facsimile plugin on a CrossPoint reader,
/// which then shows the newest fax each time it goes to sleep.
struct ReaderView: View {
    @Environment(Machine.self) private var machine
    @State private var host = ""
    @State private var edited = false
    @State private var busy = false
    @State private var finding = false
    @State private var found: String?
    @State private var message: String?

    var body: some View {
        Form {
            if machine.config?.reader == true {
                Section {
                    LabeledContent("E-READER", value: "SET UP")
                    Button("SEND NEWEST FAX") { run { try await machine.sendNewestToReader(); return "SENT. IT SHOWS THE NEXT TIME THE READER SLEEPS." } }
                    Button("REMOVE E-READER", role: .destructive) { run { try await machine.removeReader(); return "REMOVED. DELETE /PLUGINS/FACSIMILE FROM THE READER'S CARD TO STOP IT ASKING." } }
                }
            }
            Section {
                Text("1. ON THE READER, TURN ON SETTINGS > CONNECTIVITY > PLUGINS.")
                Text("2. SET SETTINGS > DISPLAY > SLEEP SCREEN TO CUSTOM.")
                Text("3. OPEN FILE TRANSFER ON THE SAME WI-FI AS THIS PHONE.")
            } header: {
                Text("CROSSPOINT READER")
            } footer: {
                Text("EACH TIME THE READER SLEEPS IT SHOWS THE TOP OF THE NEWEST FAX. IT NEEDS A SAVED WI-FI NETWORK AND 20% BATTERY TO FETCH IT.")
            }
            Section {
                TextField("ADDRESS", text: Binding(get: { host }, set: { host = $0; edited = true }), prompt: Text("10.0.5.20"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("reader-host")
                Button(finding ? "FINDING" : "FIND READER") { find() }
                    .disabled(busy || finding)
                    .accessibilityIdentifier("reader-find")
                if let found {
                    Text(found).accessibilityIdentifier("reader-found")
                }
                Button(machine.config?.reader == true ? "INSTALL AGAIN" : "INSTALL") {
                    run { try await machine.installReader(host: host); return "INSTALLED. LEAVE FILE TRANSFER, THEN PUT THE READER TO SLEEP." }
                }
                .disabled(busy || finding || host.isEmpty || machine.config?.isRegistered != true)
                .accessibilityIdentifier("reader-install")
            } footer: {
                Text("THE ADDRESS IS ON THE READER'S FILE TRANSFER SCREEN.")
            }
            if busy {
                Section { ProgressView() }
            }
            if let message {
                Section {
                    Text(message)
                        .accessibilityIdentifier("reader-message")
                }
            }
        }
        .font(.body.monospaced())
        .navigationTitle("E-READER")
        .navigationBarTitleDisplayMode(.inline)
        .task { find() }
    }

    /// Looks for a reader in File Transfer and fills ADDRESS with the first.
    private func find() {
        guard !finding else { return }
        finding = true
        found = nil
        Task {
            defer { finding = false }
            let readers = await ReaderNet.discover()
            guard let first = readers.first else {
                found = "NO READER FOUND. IS FILE TRANSFER OPEN? WRITE THE ADDRESS ON THE READER'S SCREEN."
                return
            }
            if !edited || host.isEmpty { host = first.host }
            found = readers.count == 1 ? "FOUND A READER AT \(first.host.uppercased())."
                : "FOUND \(readers.count) READERS: \(readers.map(\.host).joined(separator: ", ").uppercased())."
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                message = try await work()
            } catch {
                message = error.localizedDescription.uppercased()
            }
        }
    }
}
