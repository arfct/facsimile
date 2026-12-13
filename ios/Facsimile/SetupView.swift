import SwiftUI

/// One sheet, two steps. First the machine's name and number (and in debug
/// builds the server) and SEND CODE; then the code texted to the number and
/// CLAIM. Claiming a number is the whole account.
struct SetupView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var dismiss

    enum Step: Equatable {
        case number
        /// A code was sent to this number (E.164).
        case code(String)
    }

    /// Debug builds only: fills in and presses the sheet's own fields and
    /// buttons, pausing between steps. See DebugHooks.
    struct Drive: Equatable {
        var name: String
        var number: String
        var server: String
        var code: String
        var pause: Double
    }

    var drive: Drive?
    /// Opens on this page.
    var openPage: Page?

    @State private var name = ""
    @State private var number = ""
    @State private var server = MachineConfig.defaultServer
    @State private var code = ""
    @State private var step = Step.number
    @State private var clock = ResendClock()
    @State private var busy = false
    @State private var error: String?
    @FocusState private var codeFocused: Bool
    @State private var path: [Page] = []

    enum Page: Hashable {
        case printer
        case reader
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                switch step {
                case .number: numberStep
                case .code(let sentTo): codeStep(sentTo)
                }
                if let error {
                    Section {
                        Text(error)
                            .accessibilityIdentifier("setup-error")
                    }
                }
                if let config = machine.config, config.isRegistered {
                    Section {
                        LabeledContent("MACHINE", value: PhoneNumber.display(config.number))
                    }
                }
                Section {
                    NavigationLink(value: Page.printer) {
                        LabeledContent("PRINTER", value: machine.printer.chosen?.name ?? "NONE")
                    }
                    .accessibilityIdentifier("setup-printer")
                    NavigationLink(value: Page.reader) {
                        LabeledContent("E-READER", value: machine.config?.reader == true ? "CROSSPOINT" : "NONE")
                    }
                    .accessibilityIdentifier("setup-reader")
                }
                Section {
                    // The build number is the commit count; the commit follows it.
                    LabeledContent("VERSION", value: BuildInfo.current)
                        .accessibilityIdentifier("setup-version")
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .printer: PrinterView()
                case .reader: ReaderView()
                }
            }
            .font(.body.monospaced())
            .navigationTitle("MACHINE")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .interactiveDismissDisabled(machine.needsSetup)
        }
        .onAppear {
            if let c = machine.config {
                name = c.name
                number = c.number
                server = c.server
            }
        }
        .task {
            // A push while the sheet is still coming up is dropped.
            guard let openPage, path.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(600))
            path = [openPage]
        }
        .task {
            if let drive { await run(drive) }
        }
    }

    // MARK: Step 1

    @ViewBuilder private var numberStep: some View {
        Section {
            TextField("NAME", text: $name)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .accessibilityIdentifier("setup-name")
            TextField("FAX NO.", text: $number)
                // Digits first, and an @ reachable (the phone pad has none).
                .keyboardType(.numbersAndPunctuation)
                .textContentType(.telephoneNumber)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("setup-number")
        } footer: {
            // Numbers are off on the server (ENABLE_PHONE) until the SMS number is approved.
            Text("FOR NOW, WRITE AN EMAIL ADDRESS AS THE FAX NO. A CODE GOES TO IT BY EMAIL. TEXT MESSAGES TO PHONES COME LATER.")
        }
        #if DEBUG
        Section("SERVER") {
            TextField("SERVER", text: $server)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        #endif
    }

    // MARK: Step 2

    @ViewBuilder private func codeStep(_ sentTo: String) -> some View {
        Section {
            TextField("CODE", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($codeFocused)
                .accessibilityIdentifier("setup-code")
                .onChange(of: code) { _, typed in
                    let clean = CodeEntry.clean(typed)
                    if clean != typed { code = clean }
                }
        } header: {
            Text("CODE")
        } footer: {
            Text(CodeEntry.sentNote(to: sentTo))
        }
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Button(clock.label(now: context.date)) { Task { await sendCode() } }
                    .disabled(busy || !clock.canResend(now: context.date))
                    .accessibilityIdentifier("setup-send-again")
            }
            Button("CHANGE FAX NO.") {
                step = .number
                code = ""
                error = nil
            }
            .disabled(busy)
        }
        .onAppear { codeFocused = true }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !machine.needsSetup {
            ToolbarItem(placement: .cancellationAction) {
                Button("CANCEL") { dismiss() }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if busy {
                ProgressView()
            } else {
                switch step {
                case .number:
                    if machine.isRename(number: number, server: server) {
                        // The same machine re-saving its name keeps its claim.
                        Button("SAVE") { save() }
                            .disabled(blankName)
                    } else {
                        Button("SEND CODE") { Task { await sendCode() } }
                            .disabled(blankName || number.isEmpty)
                            .accessibilityIdentifier("setup-send-code")
                    }
                case .code(let sentTo):
                    Button("CLAIM") { Task { await claim(sentTo) } }
                        .disabled(!CodeEntry.isComplete(code))
                        .accessibilityIdentifier("setup-claim")
                }
            }
        }
    }

    private var blankName: Bool { name.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Actions

    private func save() {
        do {
            try machine.rename(name)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func sendCode() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let sent = try await machine.requestCode(number: number, server: server)
            // The review account needs no code: claim at once.
            if !sent.codeRequired {
                await claim(sent.number, withCode: false)
                return
            }
            clock = ResendClock(sentAt: Date())
            code = ""
            step = .code(sent.number)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func claim(_ sentTo: String, withCode: Bool = true) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await machine.register(name: name, number: sentTo, server: server, code: withCode ? code : nil)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Debug: step 1, SEND CODE, step 2, CLAIM, through the same state and
    /// actions the buttons use. With a wrong code the sheet stays on step 2
    /// showing the rejection.
    private func run(_ drive: Drive) async {
        let pause = Duration.seconds(drive.pause)
        name = drive.name
        number = drive.number
        server = drive.server
        try? await Task.sleep(for: pause)
        await sendCode()
        guard case .code(let sentTo) = step else { return }
        try? await Task.sleep(for: pause)
        code = CodeEntry.clean(drive.code)
        try? await Task.sleep(for: pause)
        await claim(sentTo)
    }
}
