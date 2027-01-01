import SwiftUI

/// FAX NUMBER's FAX NUMBERS: every address of the account in full, the default
/// marked, then ADD FAX NUMBER (docs/plans/2026-12-14-linked-numbers.md).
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
                NavigationLink("ADD FAX NUMBER", value: SetupView.Page.addNumber)
                    .accessibilityIdentifier("setup-add-number")
            } header: {
                Text("FAX NUMBERS")
            }
        }
    }
}

/// One address's page: the DEFAULT switch, and REMOVE when it is not the only one.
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
                    // An account always has a default, so it is turned off
                    // only by turning another number's on.
                    Toggle("DEFAULT", isOn: Binding(get: { isDefault }, set: { on in
                        if on { Task { await act { try await machine.makeDefault(number) } } }
                    }))
                    .disabled(busy || isDefault)
                    .accessibilityIdentifier("number-default")
                } footer: {
                    if isDefault, numbers.count > 1 {
                        Text("TO CHANGE IT, MAKE ANOTHER NUMBER THE DEFAULT.")
                    }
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

/// ADD FAX NUMBER: a fax number or email address, VERIFY, then the code sent to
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
                             submit: "ADD", submitID: "add-number-add",
                             onSubmit: { Task { await add(sentTo) } },
                             resend: { Task { await sendCode() } })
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
                    Text("YOU CAN RECEIVE FAXES AT ANY PHONE NUMBER OR EMAIL")
                }
            }
            if let error {
                Section {
                    Text(error).accessibilityIdentifier("add-number-error")
                }
            }
        }
        .font(.body.monospaced())
        .navigationTitle("ADD FAX NUMBER")
        .navigationBarTitleDisplayMode(.inline)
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

    /// Under the field: says before VERIFY that a text may come.
    static let note = "A CODE GOES TO IT BY TEXT MESSAGE OR EMAIL."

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

/// The code step: the CODE field with its button beside it, then SEND AGAIN on
/// its clock. The button is not in the bar: the banner of the text with the
/// code covers it there.
struct CodeSections: View {
    @Binding var code: String
    var sentTo: String
    var clock: ResendClock
    var busy: Bool
    /// The prefix of the accessibility identifiers.
    var id: String
    /// The button's label (ADD, CLAIM) and accessibility identifier.
    var submit: String
    var submitID: String
    var onSubmit: () -> Void
    var resend: () -> Void
    @FocusState private var codeFocused: Bool

    var body: some View {
        Section {
            HStack {
                TextField("CODE", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($codeFocused)
                    .accessibilityIdentifier("\(id)-code")
                    .onChange(of: code) { _, typed in
                        let clean = CodeEntry.clean(typed)
                        if clean != typed { code = clean }
                    }
                if busy {
                    ProgressView()
                } else {
                    Button(submit, action: onSubmit)
                        .buttonStyle(.borderless)
                        .disabled(!CodeEntry.isComplete(code))
                        .accessibilityIdentifier(submitID)
                }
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
        }
        .onAppear { codeFocused = true }
    }
}
