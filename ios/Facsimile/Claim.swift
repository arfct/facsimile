import Foundation

/// What can go wrong while claiming a number: asking for the code (step 1)
/// or bringing it back (step 2). The messages are the setup sheet's.
enum ClaimFailure: LocalizedError, Equatable {
    case badNumber
    case phoneDisabled
    case unsupportedDestination
    case badServer
    case codeRejected
    case tooManyTries
    case unavailable
    case offline
    case other(String)

    var errorDescription: String? {
        switch self {
        case .phoneDisabled: "CODES CANNOT GO TO A FAX NO. YET. WRITE AN EMAIL ADDRESS."
        case .unsupportedDestination: "CODES CANNOT BE TEXTED TO THAT FAX NO. WRITE AN EMAIL ADDRESS."
        case .badNumber: "NOT A FAX NO. WRITE IT WITH ITS COUNTRY CODE, E.G. +1 510 555 0142."
        case .badServer: "BAD SERVER ADDRESS."
        case .codeRejected: "WRONG OR EXPIRED CODE. CHECK THE TEXT, OR SEND AGAIN."
        case .tooManyTries: "TOO MANY CODES ASKED FOR THIS FAX NO. TRY AGAIN IN AN HOUR."
        case .unavailable: "CODES CANNOT BE SENT NOW. TRY AGAIN LATER."
        case .offline: "NO CONNECTION. TRY AGAIN WHEN THERE IS ONE."
        case .other(let s): "NOT REGISTERED. \(s.uppercased())"
        }
    }

    /// The server's answers (docs: server/README.md, "Accounts") and the
    /// network's failures, as the sheet shows them.
    static func from(_ error: Error) -> ClaimFailure {
        if let failure = error as? ClaimFailure { return failure }
        if let api = error as? APIError {
            switch (api.status, api.message) {
            case (403, "code-rejected"), (400, "bad-code"): return .codeRejected
            case (400, "bad-number"): return .badNumber
            case (400, "unsupported-destination"): return .unsupportedDestination
            case (403, "phone-disabled"): return .phoneDisabled
            case (429, _): return .tooManyTries
            case (503, _): return .unavailable
            default: return .other(api.errorDescription ?? "\(api.status)")
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .timedOut, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
                return .offline
            default: break
            }
        }
        return .other(error.localizedDescription)
    }
}

/// What can go wrong renaming a machine set up already. The messages are the
/// setup sheet's.
enum RenameFailure: LocalizedError, Equatable {
    case badName
    case unknownMachine
    case notYet
    case offline
    case other(String)

    static let maxLength = 32

    var errorDescription: String? {
        switch self {
        case .badName: "A NAME IS 1 TO \(Self.maxLength) CHARACTERS."
        case .unknownMachine: "THIS MACHINE IS NOT ON THE SERVER. SET IT UP AGAIN."
        case .notYet: "THE SERVER CANNOT RENAME MACHINES YET. TRY AGAIN LATER."
        case .offline: ClaimFailure.offline.errorDescription
        case .other(let s): "NOT RENAMED. \(s.uppercased())"
        }
    }

    /// The name as the server will keep it (no control characters, trimmed),
    /// or `.badName` when it is empty or too long.
    static func check(_ name: String) throws -> String {
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7f }))
            .trimmingCharacters(in: .whitespaces)
        // The server counts UTF-16 units, as JavaScript does.
        guard !clean.isEmpty, clean.utf16.count <= maxLength else { throw RenameFailure.badName }
        return clean
    }

    /// The server's answers to `PATCH /api/v1/machines/me` and the network's
    /// failures, as the sheet shows them.
    static func from(_ error: Error) -> RenameFailure {
        if let failure = error as? RenameFailure { return failure }
        if let api = error as? APIError {
            switch (api.status, api.message) {
            case (400, "bad-name"): return .badName
            case (401, _): return .unknownMachine
            // A server from before renaming.
            case (404, _), (405, _): return .notYet
            default: return .other(api.errorDescription ?? "\(api.status)")
            }
        }
        if ClaimFailure.from(error) == .offline { return .offline }
        return .other(error.localizedDescription)
    }
}

/// What can go wrong adding, removing or choosing the default of an
/// account's addresses. The code's own failures are the claim's.
enum AccountFailure: LocalizedError, Equatable {
    case claim(ClaimFailure)
    case unverified
    case reviewOnly
    case lastNumber
    case notFound
    case unknownMachine
    case notYet
    case other(String)

    var errorDescription: String? {
        switch self {
        case .claim(let failure): failure.errorDescription
        case .unverified: "THIS MACHINE IS NOT VERIFIED. CLAIM ITS NUMBER AGAIN."
        case .reviewOnly: "THE REVIEW ACCOUNT CANNOT ADD NUMBERS."
        case .lastNumber: "THE ONLY NUMBER CANNOT BE REMOVED."
        case .notFound: "THAT NUMBER IS NOT ON THIS ACCOUNT."
        case .unknownMachine: RenameFailure.unknownMachine.errorDescription
        case .notYet: "THE SERVER CANNOT LINK NUMBERS YET. TRY AGAIN LATER."
        case .other(let s): "NOT CHANGED. \(s.uppercased())"
        }
    }

    /// The server's answers to `/api/v1/account` (docs/plans/2026-12-14-linked-numbers.md)
    /// and the network's failures, as the sheet shows them.
    static func from(_ error: Error) -> AccountFailure {
        if let failure = error as? AccountFailure { return failure }
        if let failure = error as? ClaimFailure { return .claim(failure) }
        if let api = error as? APIError {
            switch (api.status, api.message) {
            case (403, "unverified"): return .unverified
            case (403, "review-only"): return .reviewOnly
            case (409, "last-number"): return .lastNumber
            case (404, "not-found"): return .notFound
            case (401, _): return .unknownMachine
            // A server from before linked numbers.
            case (404, _), (405, _): return .notYet
            default: break
            }
        }
        let claim = ClaimFailure.from(error)
        if case .other = claim {
            return .other((error as? APIError)?.errorDescription ?? error.localizedDescription)
        }
        return .claim(claim)
    }
}

/// The CODE field: the six digits texted to the number.
enum CodeEntry {
    static let length = 6

    /// Digits only, at most six: what the field keeps of what was typed or
    /// pasted, or offered from Messages.
    /// Under the CODE field. A number gets the code by text message; an
    /// address (which the app never names) just gets it.
    static func sentNote(to address: String) -> String {
        if PhoneNumber.isEmail(address) { return "SIX DIGITS, SENT TO \(address.uppercased())." }
        return "SIX DIGITS, SENT BY TEXT MESSAGE TO \(PhoneNumber.display(address))."
    }

    static func clean(_ text: String) -> String {
        String(text.filter(\.isASCIIDigit).prefix(length))
    }

    static func isComplete(_ text: String) -> Bool {
        text.count == length && text.allSatisfy(\.isASCIIDigit)
    }
}

/// SEND AGAIN waits 30 seconds after a code is sent.
struct ResendClock: Equatable {
    static let wait: TimeInterval = 30
    var sentAt: Date?

    func secondsLeft(now: Date = Date()) -> Int {
        guard let sentAt else { return 0 }
        return max(0, Int((Self.wait - now.timeIntervalSince(sentAt)).rounded(.up)))
    }

    func canResend(now: Date = Date()) -> Bool { secondsLeft(now: now) == 0 }

    /// The button's label: `SEND AGAIN`, or `SEND AGAIN IN 27` while it waits.
    func label(now: Date = Date()) -> String {
        let left = secondsLeft(now: now)
        return left == 0 ? "SEND AGAIN" : "SEND AGAIN IN \(left)"
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
