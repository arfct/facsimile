import SwiftUI

/// The sheet a reader's link opens (reader-pairing plan, "Apps"): the code
/// and the machine's name, and PAIR. An unclaimed machine can't pair, so the
/// sheet then says to finish setup and offers SET UP instead.
struct ReaderPairView: View {
    var code: ReaderCode
    var onSetup: () -> Void
    var onDone: () -> Void

    @Environment(Machine.self) private var machine
    @State private var busy = false
    @State private var paired = false
    @State private var message: String?

    var body: some View {
        let claimed = machine.config?.isRegistered == true
        NavigationStack {
            Form {
                Section {
                    Text(code.display)
                        .font(.title.monospaced().weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("CODE \(code.display)")
                        .accessibilityIdentifier("reader-pair-code")
                    if claimed, let name = machine.config?.name {
                        LabeledContent("MACHINE", value: name.uppercased())
                    }
                } header: {
                    Text("PAIR THIS E-READER?")
                } footer: {
                    if !claimed {
                        Text("FINISH SETUP FIRST: CLAIM A FAX NUMBER, THEN SCAN THE READER'S CODE AGAIN.")
                    } else if !paired {
                        Text("IT SHOWS THE NEWEST FAX EACH TIME IT SLEEPS. A READER PAIRED BEFORE IS REMOVED.")
                    }
                }
                if let message {
                    Section {
                        Text(message)
                            .accessibilityIdentifier("reader-pair-message")
                    }
                }
                Section {
                    Button(action: primary) {
                        Group {
                            if busy { ProgressView() } else { Text(!claimed ? "SET UP" : paired ? "DONE" : "PAIR") }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                    .font(.body.monospaced().weight(.semibold))
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("reader-pair-button")
                }
            }
            .font(.body.monospaced())
            .navigationTitle("E-READER")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !paired {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("CANCEL", action: onDone)
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(busy)
    }

    private func primary() {
        if machine.config?.isRegistered != true { return onSetup() }
        if paired { return onDone() }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                try await machine.pairReader(code)
                paired = true
                message = "PAIRED. THE READER SHOWS THE NEWEST FAX THE NEXT TIME IT SLEEPS."
            } catch {
                message = error.localizedDescription.uppercased()
            }
        }
    }
}
