import ContactsUI
import SwiftUI

/// A searchable list of the phone's contacts, one row per number: MYSELF
/// (this machine's own number) first, then PEOPLE added from links, then the
/// recent recipients, and a row for a typed number. Asks for contact access when it first appears.
struct RecipientPicker: View {
    var region: String?
    /// This machine's own number, offered first as MYSELF. Nil before setup.
    var ownNumber: String? = nil
    var recents: [Recipient]
    /// People saved from links (`people.json`), each with a handle.
    var people: [Recipient] = []
    /// Set, MYSELF opens the device list instead of being picked itself.
    var onMyself: (() -> Void)? = nil
    var onPick: (Recipient) -> Void

    @State private var access = ContactsAccess.current
    @State private var contacts: [Recipient] = []
    @State private var search = ""
    @State private var loaded = false
    @State private var showAccessPicker = false

    var body: some View {
        List {
            if let typed = PhoneNumber.address(search, region: region) {
                Section {
                    row(Recipient(name: nil, number: typed, label: nil))
                }
            }
            if let me = myself {
                Section {
                    if let onMyself {
                        Button(action: onMyself) {
                            HStack {
                                RecipientRow(recipient: me)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .foregroundStyle(.primary)
                        .accessibilityHint("LISTS THE DEVICES TO PRINT ON")
                    } else {
                        row(me)
                    }
                }
            }
            let saved = filtered(people)
            if !saved.isEmpty {
                Section("PEOPLE") {
                    ForEach(saved) { row($0) }
                }
            }
            let handles = Set(people.compactMap(\.handle))
            let recent = filtered(recents.filter { $0.number != ownNumber && !($0.handle.map(handles.contains) ?? false) })
            if !recent.isEmpty {
                Section("RECENT") {
                    ForEach(recent) { row($0) }
                }
            }
            Section {
                ForEach(filtered(contacts.filter { $0.number != ownNumber })) { row($0) }
            } header: {
                Text("CONTACTS")
            } footer: {
                footer
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "NAME OR FAX NO.")
        .keyboardType(.default)
        .navigationTitle("TO")
        .navigationBarTitleDisplayMode(.inline)
        .contactAccessPicker(isPresented: $showAccessPicker) { _ in
            Task { await load() }
        }
        .task {
            guard !loaded else { return }
            loaded = true
            access = await ContactsSource.requestAccess()
            await load()
        }
    }

    @ViewBuilder private var footer: some View {
        switch access {
        case .denied:
            Text("NO ACCESS TO CONTACTS. TYPE A FAX NO. ABOVE.")
        case .limited:
            Button("CHOOSE MORE CONTACTS") { showAccessPicker = true }
                .font(.footnote.monospaced())
        case .notDetermined, .full:
            if loaded, contacts.isEmpty {
                Text("NO CONTACTS WITH A FAX NO.")
            }
        }
    }

    private func load() async {
        access = ContactsAccess.current
        guard access.canRead else { contacts = []; return }
        contacts = await ContactsSource.recipients(region: region)
        Log.share.info("Picker shows \(contacts.count) numbers, access \(access.logName, privacy: .public)")
    }

    /// The MYSELF row, while the search is empty or matches it.
    private var myself: Recipient? {
        guard let ownNumber, !ownNumber.isEmpty else { return nil }
        let me = Recipient(name: Recipient.myselfName, number: ownNumber, label: nil)
        return filtered([me]).first
    }

    private func filtered(_ list: [Recipient]) -> [Recipient] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        let qDigits = q.filter(\.isNumber)
        return list.filter { r in
            (r.name ?? "").localizedCaseInsensitiveContains(q)
                || (!qDigits.isEmpty && r.number.contains(qDigits))
                || (r.handle?.localizedCaseInsensitiveContains(q) ?? false)
                || (PhoneNumber.isEmail(r.number) && r.number.localizedCaseInsensitiveContains(q))
        }
    }

    private func row(_ r: Recipient) -> some View {
        Button {
            onPick(r)
        } label: {
            RecipientRow(recipient: r)
        }
        .foregroundStyle(.primary)
    }
}

struct RecipientRow: View {
    var recipient: Recipient

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let name = recipient.name {
                Text(name.uppercased())
                    .font(.body.monospaced().weight(.semibold))
            }
            HStack(spacing: 8) {
                if let label = recipient.label {
                    Text(label.uppercased())
                        .foregroundStyle(.secondary)
                }
                Text(recipient.displayAddress)
            }
            .font(.footnote.monospaced())
        }
        .accessibilityElement(children: .combine)
    }
}
