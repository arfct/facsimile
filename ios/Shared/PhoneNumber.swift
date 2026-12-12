import Foundation

/// Fax numbers are phone numbers in E.164 (`+15105550142`).
///
/// The first build converts two kinds of input:
/// - a number already written with a country code (`+44 20 7946 0958`, or `0044…`);
/// - a North American number (`(510) 555-0142`, `1 510 555 0142`) when the
///   region is `+1`, which is the region of the station's own number, or of
///   the phone's locale before the station has one.
/// Anything else returns nil. Other national formats are not handled.
enum PhoneNumber {
    /// The calling code taken from an E.164 number, as far as the first
    /// build knows them: `1` for `+1…`, else nil.
    static func region(ofE164 number: String?) -> String? {
        guard let number, number.hasPrefix("+1") else { return nil }
        return "1"
    }

    /// `1` when the phone's locale is in the North American plan.
    static var localeRegion: String? {
        let nanp: Set<String> = ["US", "CA", "PR", "GU", "VI", "AS", "MP"]
        if let code = Locale.current.region?.identifier, nanp.contains(code) { return "1" }
        return nil
    }

    /// A station's address as typed: a number, made E.164 as `e164` does, or
    /// an email address (a station kind the app does not mention), checked
    /// simply as the server does and lower-cased. The contact picker lists a
    /// contact's email addresses through it too.
    static func address(_ raw: String, region: String?) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("@") { return email(trimmed) }
        return e164(trimmed, region: region)
    }

    static func isEmail(_ address: String) -> Bool { address.contains("@") }

    private static func email(_ raw: String) -> String? {
        let s = raw.lowercased()
        guard s.count <= 254,
              s.wholeMatch(of: /[a-z0-9.!#$%&'*+\/=?^_`{|}~-]{1,64}@[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+/) != nil
        else { return nil }
        return s
    }

    static func e164(_ raw: String, region: String?) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Letters mean it is not a number (vanity numbers are not handled).
        if trimmed.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) { return nil }
        let digits = trimmed.filter(\.isASCII).filter(\.isNumber)
        let plus = trimmed.hasPrefix("+") || trimmed.hasPrefix("＋")

        if plus {
            return valid("+" + digits)
        }
        if digits.hasPrefix("00") {
            return valid("+" + digits.dropFirst(2))
        }
        if region == "1" {
            if digits.count == 10, let first = digits.first, first != "0", first != "1" {
                return "+1" + digits
            }
            if digits.count == 11, digits.hasPrefix("1") {
                let rest = digits.dropFirst()
                if let first = rest.first, first != "0", first != "1" { return "+" + digits }
            }
        }
        return nil
    }

    /// E.164 allows at most 15 digits; fewer than 8 is not a phone number.
    private static func valid(_ candidate: some StringProtocol) -> String? {
        let digits = candidate.dropFirst()
        guard candidate.hasPrefix("+"), (8...15).contains(digits.count), digits.first != "0" else { return nil }
        return String(candidate)
    }

    /// For display, in the groups wording.md uses: `+1 510 555 0142`.
    /// Numbers outside `+1` keep the country code and the rest in one group.
    static func display(_ e164: String) -> String {
        guard e164.hasPrefix("+") else { return e164 }
        let d = Array(e164.dropFirst())
        if d.count == 11, d.first == "1" {
            return "+1 \(String(d[1...3])) \(String(d[4...6])) \(String(d[7...10]))"
        }
        return e164
    }
}
