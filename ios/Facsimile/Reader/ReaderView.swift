import SwiftUI

/// Setup's E-reader page (docs/plans/2026-12-13-reader-pairing.md, "Apps"):
/// the steps that put the Facsimile plugin on a CrossPoint reader and pair
/// it, and a CODE field for a code typed in rather than scanned. The reader
/// then shows the newest fax each time it goes to sleep.
struct ReaderView: View {
    @Environment(Machine.self) private var machine
    @State private var code = ""
    @State private var busy = false
    @State private var message: String?

    /// Where the server serves the plugin's files (decision 2).
    static let pluginURL = URL(string: "https://\(DeepLink.host)/crosspoint/")!

    var body: some View {
        let paired = machine.config?.reader == true
        let claimed = machine.config?.isRegistered == true
        Form {
            if paired {
                Section {
                    LabeledContent("E-READER", value: "PAIRED")
                    Button("SEND NEWEST FAX") { run { try await machine.sendNewestToReader(); return "SENT. IT SHOWS THE NEXT TIME THE READER SLEEPS." } }
                        .disabled(busy)
                    Button("REMOVE", role: .destructive) { run { try await machine.removeReader(); return "REMOVED. DELETE /PLUGINS/FACSIMILE FROM THE READER'S CARD TO STOP IT ASKING." } }
                        .disabled(busy)
                        .accessibilityIdentifier("reader-remove")
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. COPY THE PLUGIN TO /PLUGINS/FACSIMILE/ ON THE READER'S CARD, BY USB OR THE READER'S FILE TRANSFER PAGE.")
                    Link(destination: Self.pluginURL) {
                        // As typed on a computer: the path is case-sensitive.
                        Text("\(DeepLink.host)/crosspoint/").underline()
                    }
                    .accessibilityIdentifier("reader-plugin-link")
                }
                Text("2. ON THE READER, TURN ON SETTINGS > CONNECTIVITY > PLUGINS AND SET SETTINGS > DISPLAY > SLEEP SCREEN TO CUSTOM.")
                Text("3. OPEN HOME > PLUGINS > FACSIMILE ON THE READER.")
                Text("4. SCAN ITS QR CODE WITH THIS PHONE'S CAMERA, OR TYPE ITS CODE BELOW.")
            } header: {
                Text("CROSSPOINT READER")
            } footer: {
                Text("EACH TIME THE READER SLEEPS IT SHOWS THE TOP OF THE NEWEST FAX. IT NEEDS A SAVED WI-FI NETWORK AND 20% BATTERY TO FETCH IT.")
            }
            Section {
                TextField("CODE", text: $code, prompt: Text("XXXX-XXXX"))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(pair)
                    .accessibilityIdentifier("reader-code")
                Button("PAIR", action: pair)
                    .disabled(busy || !claimed || ReaderCode(code) == nil)
                    .accessibilityIdentifier("reader-pair")
            } footer: {
                if !claimed {
                    Text("CLAIM A NUMBER FIRST.")
                } else if paired {
                    Text("PAIRING ANOTHER READER REMOVES THIS ONE.")
                }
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

    private func pair() {
        guard !busy, let parsed = ReaderCode(code) else { return }
        run {
            try await machine.pairReader(parsed)
            code = ""
            return "PAIRED. THE READER SHOWS THE NEWEST FAX THE NEXT TIME IT SLEEPS."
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
