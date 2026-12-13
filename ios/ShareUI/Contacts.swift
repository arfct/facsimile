import Contacts
import Foundation

/// Reads the phone's contacts for the recipient picker. Contacts never leave
/// the phone: only the one number a fax is addressed to is sent.
enum ContactsAccess: Sendable, Equatable {
    case notDetermined, full, limited, denied

    static var current: ContactsAccess {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: .notDetermined
        case .authorized: .full
        case .limited: .limited
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    var canRead: Bool { self == .full || self == .limited }

    var logName: String {
        switch self {
        case .notDetermined: "notDetermined"
        case .full: "full"
        case .limited: "limited"
        case .denied: "denied"
        }
    }
}

enum ContactsSource {
    /// Asks for access. Returns the access afterwards; a request that throws
    /// (an extension that may not prompt) is logged and reads as the status.
    static func requestAccess() async -> ContactsAccess {
        let before = ContactsAccess.current
        guard before == .notDetermined else { return before }
        do {
            _ = try await CNContactStore().requestAccess(for: .contacts)
        } catch {
            Log.share.error("Contacts request failed: \(error.localizedDescription, privacy: .public)")
        }
        let after = ContactsAccess.current
        Log.share.info("Contacts access \(before.logName, privacy: .public) -> \(after.logName, privacy: .public)")
        return after
    }

    /// One row per phone number that converts to E.164 and one per email
    /// address, since an address is a machine too, sorted by name. Rows
    /// that would read the same (one number saved twice, or two contacts with
    /// the same name, number and label) are one row: the list is keyed by
    /// `Recipient.id`, and a key seen twice is undefined in a SwiftUI list.
    static func recipients(region: String?) async -> [Recipient] {
        await Task.detached(priority: .userInitiated) {
            let keys: [CNKeyDescriptor] = [
                CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                CNContactPhoneNumbersKey as CNKeyDescriptor,
                CNContactEmailAddressesKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
            ]
            let request = CNContactFetchRequest(keysToFetch: keys)
            request.sortOrder = .userDefault
            var rows: [Recipient] = []
            var seen = Set<String>()
            do {
                try CNContactStore().enumerateContacts(with: request) { contact, _ in
                    let full = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
                    let name = full.isEmpty ? contact.organizationName : full
                    for labeled in contact.phoneNumbers {
                        guard let number = PhoneNumber.e164(labeled.value.stringValue, region: region) else { continue }
                        let label = labeled.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) }
                        let row = Recipient(name: name.isEmpty ? nil : name, number: number, label: label)
                        if seen.insert(row.id).inserted { rows.append(row) }
                    }
                    for labeled in contact.emailAddresses {
                        // `address` also takes numbers; an email row holds only an address.
                        guard let address = PhoneNumber.address(labeled.value as String, region: region),
                              PhoneNumber.isEmail(address) else { continue }
                        let label = labeled.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) }
                        let row = Recipient(name: name.isEmpty ? nil : name, number: address, label: label)
                        if seen.insert(row.id).inserted { rows.append(row) }
                    }
                }
            } catch {
                Log.share.error("Contacts read failed: \(error.localizedDescription, privacy: .public)")
            }
            return rows
        }.value
    }
}
