import SwiftUI

/// One sheet: the station's name and number, and in debug builds the server.
/// Claiming a number is the whole account.
struct SetupView: View {
    @Environment(Station.self) private var station
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var number = ""
    @State private var server = StationConfig.defaultServer
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("NAME", text: $name)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    TextField("FAX NO.", text: $number)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                } footer: {
                    Text("YOUR PHONE NUMBER IS THIS STATION'S FAX NO.")
                }
                #if DEBUG
                Section("SERVER") {
                    TextField("SERVER", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                #endif
                if let error {
                    Section {
                        Text(error)
                    }
                }
                if let config = station.config, config.isRegistered {
                    Section {
                        LabeledContent("STATION", value: PhoneNumber.display(config.number))
                    }
                }
            }
            .font(.body.monospaced())
            .navigationTitle("STATION")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !station.needsSetup {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("CANCEL") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("SAVE") { Task { await save() } }
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || number.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(station.needsSetup)
        }
        .onAppear {
            if let c = station.config {
                name = c.name
                number = c.number
                server = c.server
            }
        }
    }

    private func save() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await station.register(name: name, number: number, server: server)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
