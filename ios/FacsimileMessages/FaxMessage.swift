import CryptoKit
import Foundation

/// A fax inside an iMessage, whole, in the message's URL: enough for the other
/// phone to draw it with nothing fetched. PROTOTYPE: the server has no `/f/`
/// page, and a real fax would carry its ID and a claim, not its content.
struct FaxMessage: Codable, Equatable {
    var from: String
    var to: String
    var html: String
    /// Photos by name, from `Self.photos`: a URL holds 5,000 characters, so a
    /// photo cannot travel in it.
    var photos: [String] = []
    var date: Date
    /// The sheet's height at 384 dots, so the bubble has its size before the
    /// sheet is drawn.
    var rows: Int

    static let dots = 384
    static let urlLimit = 5000
    /// The only photo names a message may ask for, each bundled.
    static let photos: Set<String> = ["bath"]

    var url: URL? {
        guard let json = try? JSONEncoder().encode(self) else { return nil }
        let payload = json.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let s = "https://\(DeepLink.host)/f/prototype?p=\(payload)"
        return s.count <= Self.urlLimit ? URL(string: s) : nil
    }

    init(from: String, to: String, html: String, photos: [String] = [], date: Date = Date(), rows: Int = 0) {
        self.from = from
        self.to = to
        self.html = html
        self.photos = photos
        self.date = date
        self.rows = rows
    }

    init?(url: URL?) {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host == DeepLink.host,
              var payload = parts.queryItems?.first(where: { $0.name == "p" })?.value else { return nil }
        payload = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let json = Data(base64Encoded: payload), let fax = try? JSONDecoder().decode(Self.self, from: json),
              (1...20_000).contains(fax.rows) else { return nil }
        self = fax
    }

    /// Names the drawing by what is drawn, so no message can name another's.
    var key: String {
        let what = [from, to, html, photos.joined(separator: ","), String(date.timeIntervalSince1970)].joined(separator: "\u{0}")
        return SHA256.hash(data: Data(what.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// As the renderer takes it.
    var transmission: [String: Any] {
        ["id": key, "from": ["name": from], "to": ["name": to], "date": ISO8601DateFormatter().string(from: date),
         "html": html, "photos": photos.count]
    }

    var photoURLs: [String] {
        photos.filter(Self.photos.contains).compactMap { name in
            Bundle.main.url(forResource: name, withExtension: "jpg").flatMap { try? Data(contentsOf: $0) }
                .map { "data:image/jpeg;base64,\($0.base64EncodedString())" }
        }
    }
}

extension FaxMessage {
    /// The three faxes the tray sends: a short one, a photo and a long one.
    static func samples() -> [(label: String, fax: FaxMessage)] {
        let body = "<p>Saturday, 7pm. Bring the good olive oil and nothing else. Reply by fax.</p>"
        return [
            ("SHORT", FaxMessage(from: "MARGOT", to: "INES", html: "<article data-form=\"inverse\"><h1>Dinner at ours</h1>\(body)</article>")),
            ("PHOTO", FaxMessage(from: "MARGOT", to: "INES",
                                 html: "<article><h1>Do not disturb</h1><p>Back at the machine by eight.</p><img src=\"photo:0\"></article>",
                                 photos: ["bath"])),
            ("LONG", FaxMessage(from: "MARGOT", to: "INES",
                                html: "<article data-form=\"standard\" data-checks=\"reply\"><h1>Dinner at ours</h1>\(body)</article>")),
        ]
    }
}
