import CryptoKit
import Foundation

/// A fax in an iMessage (docs/plans/2027-01-01-messages-faxes.md). The
/// message's URL is where the fax is and what opens it:
///
///     https://facsimile.fyi/f/<fax ID>#k=<secret>&n=<from>&r=<ref>&d=<sent>&h=<rows>
///
/// All but the ID is after the `#`, which a browser does not send, so the
/// secret and the name reach no server's log.
struct FaxMessage: Equatable, Sendable {
    /// As the phone made and posted it: a lower-case UUID.
    var id: String
    var secret: String
    /// The sender's name as the sheet prints it.
    var from: String
    var ref: String
    var date: Date
    /// The sheet's height at `dots`, so the bubble has its size before the
    /// sheet is drawn. 0 until it is.
    var rows = 0

    static let dots = 384
    /// What the server tells a sender such a fax went to (`LINK_RECIPIENT` in
    /// server/src/store.ts).
    static let recipient = "MESSAGES"

    static func newSecret() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init(id: String, secret: String, from: String, ref: String, date: Date, rows: Int = 0) {
        self.id = id
        self.secret = secret
        self.from = from
        self.ref = ref
        self.date = date
        self.rows = rows
    }

    var url: URL? {
        var fields = URLComponents()
        fields.queryItems = [
            URLQueryItem(name: "k", value: secret), URLQueryItem(name: "n", value: from), URLQueryItem(name: "r", value: ref),
            URLQueryItem(name: "d", value: String(Int(date.timeIntervalSince1970))), URLQueryItem(name: "h", value: String(rows)),
        ]
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = DeepLink.host
        parts.path = "/f/\(id)"
        // The page reads it as a form's fields, where a bare + is a space.
        parts.percentEncodedFragment = fields.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    /// Nil for any other URL, and for one whose fields could not have come
    /// from this app: whoever sends a message writes its URL.
    init?(url: URL?) {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host == DeepLink.host else { return nil }
        let path = parts.path.split(separator: "/")
        guard path.count == 2, path[0] == "f", let uuid = UUID(uuidString: String(path[1])) else { return nil }
        var fields = URLComponents()
        fields.percentEncodedQuery = parts.percentEncodedFragment
        func field(_ name: String) -> String? { fields.queryItems?.first { $0.name == name }?.value }
        guard let secret = field("k"), secret.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil,
              let seconds = field("d").flatMap(Int.init), (0...4_102_444_800).contains(seconds),
              let rows = field("h").flatMap(Int.init), (1...20_000).contains(rows) else { return nil }
        self.init(id: uuid.uuidString.lowercased(), secret: secret,
                  from: String((field("n") ?? "").prefix(DeepLink.nameLimit)), ref: String((field("r") ?? "").prefix(16)),
                  date: Date(timeIntervalSince1970: TimeInterval(seconds)), rows: rows)
    }

    /// Names its files on this phone. It takes the secret too, so a message
    /// with another fax's ID does not show that fax.
    var key: String {
        SHA256.hash(data: Data("\(id) \(secret)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func isExpired(now: Date = Date()) -> Bool { now.timeIntervalSince(date) >= SentStatus.hold }
}

/// How far a fax in a message got, as `GET /api/v1/faxes/{id}/link` says it
/// to this phone's account.
struct FaxMessageStatus: Codable, Equatable, Sendable {
    enum Step: String, Codable, Sendable { case waiting, delivered, printed, viewed }

    /// With this account, once PRINT was pressed on a machine of it.
    var claim: Step?
    /// With whoever it was sent to. Nil when another account sent it.
    var receipt: Step?
    /// How many more people may print it.
    var left = 0
    /// The server no longer has it: taken back, or its 99 hours are over.
    var isGone: Bool? = nil

    /// What the sender's bubble says; nil when there is nothing to say.
    func sentLabel(isExpired: Bool) -> String? {
        switch receipt {
        case .viewed: DeliveryStatus.viewed.label
        case .printed: DeliveryStatus.printed.label
        case .delivered: DeliveryStatus.ok.label
        case .waiting, nil: isExpired ? "EXPIRED" : isGone == true ? "TAKEN BACK" : receipt == nil ? nil : DeliveryStatus.waiting.label
        }
    }

    /// What a received bubble says; nil when PRINT can be pressed.
    func receivedLabel(isExpired: Bool) -> String? {
        if claim == .delivered { return "ON THE ROLL" }
        if isExpired { return "EXPIRED" }
        if isGone == true { return "TAKEN BACK" }
        if claim != nil { return "SENT TO YOUR MACHINE" }
        return left > 0 ? nil : "ALL PRINTED"
    }

    /// Nothing more to ask the server.
    func isSettled(isMine: Bool) -> Bool {
        isGone == true || (isMine ? receipt == .viewed : claim == .delivered)
    }
}
