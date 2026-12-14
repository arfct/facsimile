import SwiftUI

/// FAX NUMBER: one sheet, two steps. First the machine's name and number,
/// and VERIFY beside the number; then the code sent to it and CLAIM. The
/// server is not shown: it is the default, or a debug hook's. Claiming a number is the whole account. Below, the
/// MACHINES a fax comes out on (`MachinesSection`).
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
    /// Opens on this page (debug).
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
        /// A machine's page: a printer, or ON SCREEN with nil.
        case machine(UUID?)
        case addMachine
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
                        // The whole number or address, wrapped when long, never cut short.
                        LabeledContent("NUMBER") {
                            Text(PhoneNumber.display(config.number))
                                .lineLimit(nil)
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("setup-machine-number")
                    }
                }
                if step == .number {
                    MachinesSection()
                    Section {
                        NavigationLink(value: Page.reader) {
                            LabeledContent("E-READER", value: machine.config?.reader == true ? "CROSSPOINT" : "NONE")
                        }
                        .accessibilityIdentifier("setup-reader")
                    }
                }
                Section {
                    // The build number is the commit count; the commit follows it.
                    LabeledContent("VERSION", value: BuildInfo.current)
                        .accessibilityIdentifier("setup-version")
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .machine(let id): MachineView(id: id)
                case .addMachine: AddMachineView()
                case .reader: ReaderView()
                }
            }
            .font(.body.monospaced())
            .navigationTitle("FAX NUMBER")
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
            if machine.config?.isRegistered == true {
                // Set up already: the name is a row of its own, saved with SAVE.
                LabeledContent("NAME") { nameField.multilineTextAlignment(.trailing) }
            } else {
                nameField
            }
            HStack {
                TextField("FAX NO.", text: $number)
                    // Digits first, and an @ reachable (the phone pad has none).
                    .keyboardType(.numbersAndPunctuation)
                    .textContentType(.telephoneNumber)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("setup-number")
                if busy {
                    ProgressView()
                } else {
                    // The number already claimed needs no code: SAVE renames.
                    Button("VERIFY") { Task { await sendCode() } }
                        .buttonStyle(.borderless)
                        .disabled(blankName || number.isEmpty || machine.isRename(number: number, server: server))
                        .accessibilityIdentifier("setup-verify")
                }
            }
        } footer: {
            // Numbers are off on the server (ENABLE_PHONE) until the SMS number is approved.
            Text("EMAIL FOR NOW. PHONE SUPPORT COMING SOON")
        }
    }

    private var nameField: some View {
        TextField("NAME", text: $name)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .submitLabel(machine.isRename(number: number, server: server) ? .done : .next)
            .accessibilityIdentifier("setup-name")
            .onSubmit {
                if !busy, !blankName, machine.isRename(number: number, server: server) {
                    Task { await save() }
                }
            }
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
            switch step {
            case .number:
                // VERIFY sits beside the FAX NO. field. The same machine
                // re-saving its name keeps its claim.
                if machine.isRename(number: number, server: server) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("SAVE") { Task { await save() } }
                            .disabled(blankName)
                            .accessibilityIdentifier("setup-save")
                    }
                }
            case .code(let sentTo):
                if busy {
                    ProgressView()
                } else {
                    Button("CLAIM") { Task { await claim(sentTo) } }
                        .disabled(!CodeEntry.isComplete(code))
                        .accessibilityIdentifier("setup-claim")
                }
            }
        }
    }

    private var blankName: Bool { name.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Actions

    private func save() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await machine.rename(name)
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

    /// Debug: step 1, VERIFY, step 2, CLAIM, through the same state and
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
