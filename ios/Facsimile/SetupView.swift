import SwiftUI

/// FAX NUMBER: one sheet, two steps. First the machine's name and number,
/// and VERIFY beside the number; then the code sent to it and CLAIM. The
/// server is not shown: it is the default, or a debug hook's. Once claimed,
/// the account's FAX NUMBERS (`NumbersSection`), then the MACHINES a fax comes
/// out on (`MachinesSection`).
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
    @State private var path: [Page] = []
    /// `connected` when ADD MACHINE last opened a page of its own.
    @State private var connectedBefore = 0

    enum Page: Hashable {
        /// A machine's page: a printer, or ON SCREEN with nil.
        case machine(UUID?)
        case addMachine
        /// ADD BY SERVER, and a printer added that way by its machine ID.
        case addByServer
        case serverPrinter(String)
        case reader
        /// An address of the account's page.
        case number(String)
        case addNumber
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { scroll in
            Form {
                if machine.signedOut {
                    Section { Text(Machine.signedOutNote).accessibilityIdentifier("setup-signed-out") }
                }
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
                NumbersSection()
                if step == .number {
                    MachinesSection()
                    if !machine.needsSetup {
                        NotificationsSection()
                        // docs/plans/2026-12-20-viewed-printed.md, decision 9.
                        Section {
                            Toggle("READ RECEIPTS", isOn: Binding(get: { machine.receiptsOn }, set: { machine.setReceipts($0) }))
                                .accessibilityIdentifier("setup-receipts")
                        }
                        Section {
                            Toggle("HD PREVIEWS", isOn: Binding(get: { machine.hdPreviews }, set: { machine.setHDPreviews($0) }))
                                .accessibilityIdentifier("setup-hd-previews")
                        }
                    }
                }
                Section {
                    // The build number is the commit count; the commit follows it.
                    LabeledContent("VERSION", value: BuildInfo.current)
                        .accessibilityIdentifier("setup-version")
                        .id("setup-version")
                }
            }
            #if DEBUG
            // FACSIMILE_SETUP_SCROLL=end: opens at READ RECEIPTS and VERSION, for screenshots.
            .task {
                guard ProcessInfo.processInfo.environment["FACSIMILE_SETUP_SCROLL"] == "end" else { return }
                try? await Task.sleep(for: .seconds(1))
                scroll.scrollTo("setup-version", anchor: .bottom)
            }
            #endif
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .machine(let id): MachineView(id: id)
                case .addMachine: AddMachineView()
                case .addByServer: AddByServerView()
                case .serverPrinter(let id): ServerPrinterView(id: id)
                case .reader: ReaderView()
                case .number(let n): NumberView(number: n)
                case .addNumber: AddNumberView()
                }
            }
            .onChange(of: path) { old, new in
                // Back from ADD BY SERVER or the e-reader's page: past ADD
                // MACHINE to the list when one was connected there.
                if old == [.addMachine], new.count == 2 { connectedBefore = connected }
                if old.count == 2, new == [.addMachine], connected > connectedBefore { path = [] }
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
        .task {
            // The account as the server has it now: another machine may have changed it.
            await machine.refreshAccount()
        }
    }

    // MARK: Step 1

    @ViewBuilder private var numberStep: some View {
        if machine.config?.isRegistered == true {
            // Set up already: the name is a row of its own, saved with SAVE. The
            // addresses are FAX NUMBERS, below.
            Section {
                LabeledContent("NAME") { nameField.multilineTextAlignment(.trailing) }
            }
        } else {
            claimSection
        }
    }

    @ViewBuilder private var claimSection: some View {
        Section {
            nameField
            HStack {
                FaxNumberField(text: $number, id: "setup-number")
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
            Text(FaxNumberField.note)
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
        CodeSections(code: $code, sentTo: sentTo, clock: clock, busy: busy, id: "setup",
                     submit: "CLAIM", submitID: "setup-claim",
                     onSubmit: { Task { await claim(sentTo) } },
                     resend: { Task { await sendCode() } })
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if step != .number {
            // The only way out of this step before the first claim, when the
            // sheet cannot be closed.
            ToolbarItem(placement: .cancellationAction) {
                Button("BACK") {
                    step = .number
                    code = ""
                    error = nil
                }
                .disabled(busy)
                .accessibilityIdentifier("setup-back")
            }
        } else if !machine.needsSetup {
            ToolbarItem(placement: .cancellationAction) {
                Button("CANCEL") { dismiss() }
            }
        }
        // VERIFY and CLAIM sit beside their fields. The same machine
        // re-saving its name keeps its claim.
        if step == .number, machine.isRename(number: number, server: server) {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button("SAVE") { Task { await save() } }
                        .disabled(blankName)
                        .accessibilityIdentifier("setup-save")
                }
            }
        }
    }

    /// The machines in the list that ADD MACHINE's own pages connect.
    private var connected: Int { machine.serverPrinters.list.count + (machine.config?.reader == true ? 1 : 0) }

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

/// NOTIFICATIONS: the INCOMING FAX alert. The switch keeps its own state so
/// it goes back to off when iOS does not allow notifications.
private struct NotificationsSection: View {
    @Environment(Machine.self) private var machine
    @State private var on = false

    var body: some View {
        Section {
            Toggle("NOTIFICATIONS", isOn: Binding(get: { on }, set: { next in
                on = next
                Task {
                    await machine.setNotifications(next)
                    on = machine.notificationsOn
                }
            }))
            .accessibilityIdentifier("setup-notifications")
        } footer: {
            if machine.notificationsAllowed == .denied {
                Text("NOTIFICATIONS ARE BLOCKED FOR FACSIMILE. TURN THIS ON TO OPEN SETTINGS.")
            }
        }
        .task {
            await machine.refreshNotifications()
            on = machine.notificationsOn
        }
        .onChange(of: machine.notificationsOn) { _, now in on = now }
    }
}
