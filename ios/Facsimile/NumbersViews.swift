import SwiftUI

/// FAX NUMBER's NUMBERS: every address of the account in full, the default
/// marked, then ADD NUMBER (docs/plans/2026-12-14-linked-numbers.md).
struct NumbersSection: View {
    @Environment(Machine.self) private var machine

    var body: some View {
        if let config = machine.config, config.isRegistered {
            Section {
                ForEach(config.numbers) { n in
                    NavigationLink(value: SetupView.Page.number(n.number)) {
                        HStack(alignment: .firstTextBaseline) {
                            // The whole number or address, wrapped when long, never cut short.
                            Text(PhoneNumber.display(n.number))
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if n.number == config.fromNumber {
                                Text("DEFAULT")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .accessibilityIdentifier("setup-number-\(n.number)")
                }
                NavigationLink("ADD NUMBER", value: SetupView.Page.addNumber)
                    .accessibilityIdentifier("setup-add-number")
            } header: {
                Text("NUMBERS")
            } footer: {
                Text("A FAX TO ANY OF THESE COMES OUT HERE. FAXES GO OUT FROM THE DEFAULT.")
            }
        }
    }
}

/// One address's page: MAKE DEFAULT, and REMOVE when it is not the only one.
struct NumberView: View {
    let number: String
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?
    @State private var confirming = false

    var body: some View {
        let numbers = machine.config?.numbers ?? []
        let isDefault = machine.config?.fromNumber == number
        Form {
            Section {
                Text(PhoneNumber.display(number))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("number-address")
            }
            if numbers.contains(where: { $0.number == number }) {
                Section {
                    LabeledContent("DEFAULT", value: isDefault ? "YES" : "NO")
                        .accessibilityIdentifier("number-default")
                    if !isDefault {
                        Button("MAKE DEFAULT") { Task { await act { try await machine.makeDefault(number) } } }
                            .disabled(busy)
                            .accessibilityIdentifier("number-make-default")
                    }
                } footer: {
                    Text("FAXES GO OUT FROM THE DEFAULT.")
                }
                if numbers.count > 1 {
                    Section {
                        Button("REMOVE", role: .destructive) { confirming = true }
                            .disabled(busy)
                            .accessibilityIdentifier("number-remove")
                    }
                }
            }
            if busy {
                Section { ProgressView() }
            }
            if let error {
                Section {
                    Text(error).accessibilityIdentifier("number-error")
                }
            }
        }
        .font(.body.monospaced())
        .navigationTitle("NUMBER")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("REMOVE \(PhoneNumber.display(number))?", isPresented: $confirming, titleVisibility: .visible) {
            Button("REMOVE", role: .destructive) {
                Task {
                    await act { try await machine.unlinkNumber(number) }
                    if error == nil { dismiss() }
                }
            }
        } message: {
            Text("FAXES TO IT WILL NO LONGER COME OUT HERE.")
        }
    }

    private func act(_ work: () async throws -> Void) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await work()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// ADD NUMBER: a fax number or email address, VERIFY, then the code sent to
/// it and ADD. The fields, clock and errors are the claim's.
struct AddNumberView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var dismiss

    @State private var number = ""
    @State private var code = ""
    @State private var sentTo: String?
    @State private var clock = ResendClock()
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            if let sentTo {
                CodeSections(code: $code, sentTo: sentTo, clock: clock, busy: busy, id: "add-number",
                             resend: { Task { await sendCode() } },
                             change: {
                                 self.sentTo = nil
                                 code = ""
                                 error = nil
                             })
            } else {
                Section {
                    HStack {
                        FaxNumberField(text: $number, id: "add-number-number")
                        if busy {
                            ProgressView()
                        } else {
                            Button("VERIFY") { Task { await sendCode() } }
                                .buttonStyle(.borderless)
                                .disabled(number.isEmpty)
                                .accessibilityIdentifier("add-number-verify")
                        }
                    }
                } footer: {
                    Text(FaxNumberField.note)
                }
            }
            if let error {
                Section {
                    Text(error).accessibilityIdentifier("add-number-error")
                }
            }
        }
        .font(.body.monospaced())
        .navigationTitle("ADD NUMBER")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let sentTo {
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("ADD") { Task { await add(sentTo) } }
                            .disabled(!CodeEntry.isComplete(code))
                            .accessibilityIdentifier("add-number-add")
                    }
                }
            }
        }
    }

    private func sendCode() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let sent = try await machine.requestLinkCode(number: number)
            // The review account needs no code; the server answers it.
            if !sent.codeRequired {
                await add(sent.number, withCode: false)
                return
            }
            clock = ResendClock(sentAt: Date())
            code = ""
            sentTo = sent.number
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func add(_ address: String, withCode: Bool = true) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await machine.linkNumber(address, code: withCode ? code : nil)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: Shared with the claim

/// The FAX NO. field: a fax number or email address.
struct FaxNumberField: View {
    @Binding var text: String
    var id: String

    /// Under the field. Numbers are off on the server (ENABLE_PHONE) until
    /// the SMS number is approved.
    static let note = "EMAIL FOR NOW. PHONE SUPPORT COMING SOON"

    var body: some View {
        TextField("FAX NO.", text: $text)
            // Digits first, and an @ reachable (the phone pad has none).
            .keyboardType(.numbersAndPunctuation)
            .textContentType(.telephoneNumber)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier(id)
    }
}

/// The code step: the CODE field, then SEND AGAIN on its clock and CHANGE
/// FAX NO.
struct CodeSections: View {
    @Binding var code: String
    var sentTo: String
    var clock: ResendClock
    var busy: Bool
    /// The prefix of the accessibility identifiers.
    var id: String
    var resend: () -> Void
    var change: () -> Void
    @FocusState private var codeFocused: Bool

    var body: some View {
        Section {
            TextField("CODE", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($codeFocused)
                .accessibilityIdentifier("\(id)-code")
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
                Button(clock.label(now: context.date), action: resend)
                    .disabled(busy || !clock.canResend(now: context.date))
                    .accessibilityIdentifier("\(id)-send-again")
            }
            Button("CHANGE FAX NO.", action: change)
                .disabled(busy)
        }
        .onAppear { codeFocused = true }
    }
}
