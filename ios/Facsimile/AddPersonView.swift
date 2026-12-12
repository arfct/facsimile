import SwiftUI

/// The sheet a link opens over the roll (deep-links plan, "The add sheet"):
/// the name in an editable field, the handle under it in small type, and two
/// actions. ADD saves the person; FAX saves them and opens the FAX sheet
/// addressed to them.
struct AddPersonView: View {
    var link: DeepLink
    var onAdd: (Person) -> Void
    var onFax: (Person) -> Void
    var onCancel: () -> Void

    @State private var name: String
    @FocusState private var nameFocused: Bool

    init(link: DeepLink, onAdd: @escaping (Person) -> Void, onFax: @escaping (Person) -> Void, onCancel: @escaping () -> Void) {
        self.link = link
        self.onAdd = onAdd
        self.onFax = onFax
        self.onCancel = onCancel
        _name = State(initialValue: link.name?.uppercased() ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("NAME", text: $name)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .focused($nameFocused)
                        .font(.title3.monospaced().weight(.semibold))
                        .onChange(of: name) { _, new in
                            if new.count > DeepLink.nameLimit { name = String(new.prefix(DeepLink.nameLimit)) }
                        }
                    Text("~" + link.handle)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("HANDLE \(link.handle)")
                } footer: {
                    Text("SAVED ON THIS PHONE ONLY.")
                }
                Section {
                    HStack(spacing: 12) {
                        Button { onAdd(save()) } label: {
                            Text("ADD").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Button { onFax(save()) } label: {
                            Text("FAX").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .font(.body.monospaced().weight(.semibold))
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .font(.body.monospaced())
            .navigationTitle("PERSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("CANCEL", action: onCancel)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() -> Person {
        FaxStore.shared.savePerson(handle: link.handle, name: name.uppercased())
    }
}
