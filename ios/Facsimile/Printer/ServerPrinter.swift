import Foundation
import Observation
import Security

/// An Epson TM-m30III that fetches faxes from the server itself, by Server
/// Direct Print: a machine of its own on the account, claimed by this phone
/// (`ADD BY SERVER`). docs/plans/2026-12-20-epson-server-direct-print.md,
/// decisions 1, 10 and 11.
///
/// `epsonID` is the printer's credential, typed into its Web Config page. It
/// comes only in the claim's answer, so it is kept in the Keychain to show
/// again. It is never logged.
struct ServerPrinter: Codable, Sendable, Hashable, Identifiable {
    /// The printer's machine ID on the server.
    var id: String
    var name: String
    var epsonID: String
    /// The server it was claimed on, for its URL.
    var server: String
    var added: Date
}

/// The claim's text and the server's answer, kept apart from the network so
/// they are tested. Shared with Android's ServerPrinters.kt.
enum ServerPrinterSetup {
    static let name = "TM-M30III"
    static let kind = "bridge"
    static let width = 576
    static let transport = "epson-sdp"
    /// Seconds between the printer's requests (plan, decision 9).
    static let interval = 5
    static let path = "/api/v1/machines"

    /// The claim's body: the printer joins this machine's address.
    static func body(number: String) -> [String: Any] {
        ["name": name, "number": number, "kind": kind, "width": width, "transport": transport]
    }

    /// What the server answers a claim with: the usual claim plus `epson_id`.
    struct Claim: Decodable, Sendable, Equatable {
        var id: String
        var name: String?
        var transport: String?
        var epsonID: String?

        enum CodingKeys: String, CodingKey {
            case id, name, transport
            case epsonID = "epson_id"
        }
    }

    /// The printer's machine and its ID; a server that gave no `epson_id`
    /// is `ServerPrinterFailure.noID`.
    static func parse(_ data: Data, server: String, now: Date = Date()) throws -> ServerPrinter {
        guard let claim = try? JSONDecoder().decode(Claim.self, from: data) else { throw ServerPrinterFailure.noID }
        guard let epsonID = claim.epsonID, !epsonID.isEmpty else { throw ServerPrinterFailure.noID }
        return ServerPrinter(id: claim.id, name: claim.name ?? name, epsonID: epsonID, server: server, added: now)
    }

    /// The URL the printer posts to: `print.facsimile.fyi` for the public
    /// server (its own host, plan decision 2), else the server's own origin
    /// (`wrangler dev` serves every path on one).
    static func url(server: String) -> String {
        let trimmed = server.hasSuffix("/") ? String(server.dropLast()) : server
        if let host = URL(string: trimmed)?.host?.lowercased(), host == "facsimile.fyi" || host == "print.facsimile.fyi" {
            return "https://print.facsimile.fyi/v1/epson"
        }
        return trimmed + "/v1/epson"
    }

    /// What to do at the printer, in order.
    static let steps = [
        "IN A BROWSER ON THE PRINTER'S NETWORK, OPEN HTTP://<PRINTER ADDRESS>/ AND SIGN IN.",
        "OPEN TM-INTELLIGENT, THEN SERVER DIRECT PRINT.",
        "UNDER SERVER 1, TYPE THE URL, INTERVAL 5 AND THE ID ABOVE.",
        "CHECK SERVER AUTHENTICATION, THEN PRESS SET.",
    ]

    static let explanation = "THE PRINTER GETS FAXES FROM THE SERVER ITSELF, OVER ITS OWN NETWORK, WITH THIS PHONE OFF OR AWAY. IT BECOMES A MACHINE ON THIS ACCOUNT."

    /// Decision 11: a printer on this phone's list that could be the same
    /// TM-m30III, printing faxes, would print each fax twice. The phone
    /// cannot tell (no serial over the server), so it asks.
    /// The default prints whether or not PRINTS FAXES is on, so it counts.
    static func duplicates(_ printers: [PrinterChoice], isDefault: (UUID) -> Bool = { _ in false }) -> [PrinterChoice] {
        printers.filter { $0.profile == .tmm30iii && ($0.enabled || isDefault($0.id)) }
    }

    static let duplicateNote = "THIS PRINTER NOW GETS FAXES FROM THE SERVER. STOP PRINTING THEM FROM THIS PHONE?"

    /// The list's status: from the account's machines, which give `seen`
    /// once the printer has asked for a fax.
    static func status(seen: String?) -> String {
        seen == nil ? "WAITING FOR THE PRINTER" : "CONNECTED"
    }
}

/// What can go wrong adding a printer by server. The messages are the sheet's.
enum ServerPrinterFailure: LocalizedError, Equatable {
    case notSupported
    case notSetUp
    case unverified
    case noID
    case offline
    case other(String)

    var errorDescription: String? {
        switch self {
        case .notSupported: "THE SERVER DOES NOT SUPPORT THIS YET."
        case .notSetUp: "SET UP THIS PHONE'S FAX NO. FIRST."
        case .unverified: "THIS MACHINE IS NOT VERIFIED. CLAIM ITS NUMBER AGAIN FIRST."
        case .noID: "THE SERVER GAVE NO ID FOR THE PRINTER. TRY AGAIN LATER."
        case .offline: ClaimFailure.offline.errorDescription
        case .other(let s): "NOT ADDED. \(s.uppercased())"
        }
    }

    static func from(_ error: Error) -> ServerPrinterFailure {
        if let failure = error as? ServerPrinterFailure { return failure }
        if let api = error as? APIError {
            switch (api.status, api.message) {
            case (400, "bad-transport"), (400, "bad-kind"): return .notSupported
            case (401, _), (403, _): return .unverified
            default: return .other(api.errorDescription ?? "\(api.status)")
            }
        }
        if case .offline = ClaimFailure.from(error) { return .offline }
        return .other(error.localizedDescription)
    }
}

/// Where the records are kept: the Keychain in the app, memory in tests.
protocol ServerPrinterVault: Sendable {
    func read() -> Data?
    func write(_ data: Data?)
}

/// One Keychain item, this device only, readable after the first unlock so
/// a background launch can list it.
struct KeychainServerPrinterVault: ServerPrinterVault {
    var service = "com.artifact.facsimile.server-printers"
    var account = "printers"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    func write(_ data: Data?) {
        SecItemDelete(query as CFDictionary)
        guard let data else { return }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { Log.machine.error("Server printers not kept: \(status, privacy: .public)") }
    }
}

/// The printers this phone added by server, and what the server last said of
/// each. One per app, on `Machine`.
@MainActor
@Observable
final class ServerPrinters {
    private(set) var list: [ServerPrinter]
    /// Each printer's `seen` from the account's machines; a printer the
    /// server listed without one has not asked yet.
    private(set) var seen: [String: String] = [:]
    @ObservationIgnored private let vault: ServerPrinterVault

    init(vault: ServerPrinterVault = KeychainServerPrinterVault()) {
        self.vault = vault
        self.list = Self.decode(vault.read())
    }

    static func decode(_ data: Data?) -> [ServerPrinter] {
        guard let data else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ServerPrinter].self, from: data)) ?? []
    }

    static func encode(_ list: [ServerPrinter]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(list)
    }

    func printer(_ id: String) -> ServerPrinter? { list.first { $0.id == id } }

    /// Keeps `p`, replacing one with its ID.
    func add(_ p: ServerPrinter) {
        list = list.filter { $0.id != p.id } + [p]
        save()
    }

    /// Forgets `id` on this phone. The server has no call to take a machine
    /// off the account, so the printer stays there until it is unheard of.
    func remove(_ id: String) {
        list.removeAll { $0.id == id }
        seen[id] = nil
        save()
    }

    func status(_ id: String) -> String {
        ServerPrinterSetup.status(seen: seen[id])
    }

    /// Takes the account's machines' `seen`.
    func update(from machines: [OwnMachine]) {
        var next: [String: String] = [:]
        for m in machines where list.contains(where: { $0.id == m.id }) {
            if let s = m.seen { next[m.id] = s }
        }
        seen = next
    }

    func debugReplace(_ list: [ServerPrinter], seen: [String: String] = [:]) {
        self.list = list
        self.seen = seen
        save()
    }

    private func save() {
        vault.write(list.isEmpty ? nil : Self.encode(list))
    }
}

extension APIClient {
    /// `POST /api/v1/machines` for a printer by server, with this machine's
    /// token: the printer joins `number`'s account with no code.
    func serverPrinterRequest(number: String) throws -> URLRequest {
        let base = server.absoluteString.hasSuffix("/") ? String(server.absoluteString.dropLast()) : server.absoluteString
        var request = URLRequest(url: URL(string: base + ServerPrinterSetup.path)!)
        request.httpMethod = "POST"
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ServerPrinterSetup.body(number: number))
        return request
    }

    /// Claims a printer by server. 400 `bad-transport` from a server without it.
    func claimServerPrinter(number: String) async throws -> Data {
        let request = try serverPrinterRequest(number: number)
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 201 else {
            Log.api.error("POST \(ServerPrinterSetup.path, privacy: .public) -> \(status)")
            throw APIError(status: status, message: Self.message(from: data))
        }
        return data
    }
}

extension Machine {
    /// ADD BY SERVER: claims the printer on this machine's address and keeps
    /// its ID. Throws a `ServerPrinterFailure`.
    func addServerPrinter() async throws -> ServerPrinter {
        guard let config, config.isRegistered, let client = APIClient(config: config) else { throw ServerPrinterFailure.notSetUp }
        do {
            let data = try await client.claimServerPrinter(number: config.number)
            let p = try ServerPrinterSetup.parse(data, server: config.server)
            serverPrinters.add(p)
            Log.machine.info("Added a printer by server: \(p.id, privacy: .public)")
            return p
        } catch {
            let failure = ServerPrinterFailure.from(error)
            Log.machine.error("Printer by server not added: \(String(describing: failure), privacy: .public)")
            throw failure
        }
    }

    /// Reads the account's machines for each printer by server's status.
    func refreshServerPrinters() async {
        guard !serverPrinters.list.isEmpty, let config, config.isRegistered, let client = APIClient(config: config) else { return }
        do {
            serverPrinters.update(from: try await client.accountMachines())
        } catch {
            Log.machine.error("Account machines not read: \(error.localizedDescription, privacy: .public)")
        }
    }
}
