import SwiftUI

/// Setup's E-reader page: puts the Facsimile plugin on a CrossPoint reader,
/// which then shows the newest fax each time it goes to sleep.
struct ReaderView: View {
    @Environment(Machine.self) private var machine
    @State private var host = "crosspoint.local"
    @State private var busy = false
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
                TextField("READER", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("reader-host")
                Button(machine.config?.reader == true ? "INSTALL AGAIN" : "INSTALL") {
                    run { try await machine.installReader(host: host); return "INSTALLED. LEAVE FILE TRANSFER, THEN PUT THE READER TO SLEEP." }
                }
                .disabled(busy || machine.config?.isRegistered != true)
                .accessibilityIdentifier("reader-install")
            } footer: {
                Text("THE READER'S ADDRESS IS SHOWN ON ITS FILE TRANSFER SCREEN.")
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
