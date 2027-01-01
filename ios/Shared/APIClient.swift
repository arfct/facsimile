import Foundation

/// An HTTP error from the server, with the body's text when it has one.
struct APIError: LocalizedError, Sendable {
    var status: Int
    var message: String

    var errorDescription: String? { "\(status) \(message)" }

    /// The server does not know the machine's token. Its own words, so
    /// another 401 on the way does not count.
    var isSignedOut: Bool { status == 401 && message == "unauthorized" }
}

/// The wire in docs/plans/2026-12-12-first-build.md, "The wire".
/// `/api/v1` is for sending, `/v1` for receiving; in `wrangler dev` both are
/// on one origin.
struct APIClient: Sendable {
    var server: URL
    var token: String?

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        // The poll holds the request for up to 25 s.
        c.timeoutIntervalForRequest = 45
        c.timeoutIntervalForResource = 120
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    /// Lets the server limit the codes one run of the app asks for. Made anew
    /// at each launch and never stored, so it does not identify the phone.
    static let codeSession = UUID().uuidString.lowercased()

    init(server: URL, token: String? = nil) {
        self.server = server
        self.token = token
    }

    init?(config: MachineConfig) {
        guard let url = URL(string: config.server) else { return nil }
        self.init(server: url, token: config.token)
    }

    struct Registration: Decodable, Sendable {
        var id: String
        var token: String
        var handle: String?
        /// The account the claim joined; absent from a server from before.
        var sendFrom: String?
        var numbers: [LinkedNumber]?

        var account: Account? {
            guard let sendFrom, let numbers, !numbers.isEmpty else { return nil }
            return Account(sendFrom: sendFrom, numbers: numbers)
        }
    }

    /// The parts of the send response the app reads.
    struct Sent: Sendable {
        var ref: String
        var transmissions: Int
        /// One per distinct address; absent from a repeated send (`200`).
        var recipients: [RecipientResult] = []
    }

    /// One recipient's outcome in the send response: `status` 201 (delivered),
/// 202 (held until someone claims the address), or 404 with `error: "unclaimed"`.
    struct RecipientResult: Sendable, Equatable {
        var to: String
        var status: Int
        var error: String?
    }

    // MARK: Accounts

    /// Asks the server to text a code to `number`. 202 when it is on its way.
    /// Returns false when the server answers `{ "codeRequired": false }` (the
    /// review account): then the claim is made with no code.
    func requestCode(number: String) async throws -> Bool {
        let data = try await send("POST", "/api/v1/verifications", json: ["number": number, "session": Self.codeSession], auth: false, expect: [200, 202])
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (body?["codeRequired"] as? Bool) ?? true
    }

    /// Claims `number` with the code texted to it, or with none when the
    /// server needs none. 403 `code-rejected` for a wrong or expired code.
    func register(name: String, number: String, code: String?, kind: String = "phone", width: Int = 384) async throws -> Registration {
        var body: [String: Any] = ["name": name, "number": number, "kind": kind, "width": width]
        if let code { body["code"] = code }
        let data = try await send("POST", "/api/v1/machines", json: body, auth: false, expect: [200, 201])
        return try JSONDecoder().decode(Registration.self, from: data)
    }

    /// Renames this machine: the name faxes it sends from now on are headed
    /// with. Returns the name as the server stored it. 400 `bad-name`.
    func rename(name: String) async throws -> String {
        let data = try await perform(try renameRequest(name: name), expect: [200]).0
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return body?["name"] as? String ?? name
    }

    /// `PATCH /api/v1/machines/me` with `{ name }` and the token.
    func renameRequest(name: String) throws -> URLRequest {
        var request = makeRequest("PATCH", "/api/v1/machines/me", auth: true)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name])
        return request
    }

    // MARK: Linked numbers

    /// `GET /api/v1/account`: this machine's account.
    func account() async throws -> Account {
        try await JSONDecoder().decode(Account.self, from: send("GET", "/api/v1/account", json: nil, auth: true, expect: [200]))
    }

    /// `GET /api/v1/account/machines`: the account's other machines, the
    /// most recently seen first (MYSELF's OTHER MACHINES).
    func accountMachines() async throws -> [OwnMachine] {
        struct List: Decodable { var machines: [OwnMachine] }
        return try await JSONDecoder().decode(List.self, from: send("GET", "/api/v1/account/machines", json: nil, auth: true, expect: [200])).machines
    }

    /// Links `number` to the account with the code sent to it.
    func linkNumber(_ number: String, code: String?) async throws -> Account {
        var body: [String: Any] = ["number": number]
        if let code { body["code"] = code }
        return try await JSONDecoder().decode(Account.self, from: send("POST", "/api/v1/account/numbers", json: body, auth: true, expect: [200, 201]))
    }

    /// Takes `number` off the account. 409 `last-number` for the only one.
    func unlinkNumber(_ number: String) async throws -> Account {
        try await JSONDecoder().decode(Account.self, from: send("DELETE", Self.numberPath(number), json: nil, auth: true, expect: [200]))
    }

    /// Makes `number` the address faxes go out from.
    func setDefault(_ number: String) async throws -> Account {
        try await JSONDecoder().decode(Account.self, from: send("PUT", "/api/v1/account/default", json: ["number": number], auth: true, expect: [200]))
    }

    /// `/api/v1/account/numbers/{number}`, the address URL-encoded (`+` and `@` too).
    static func numberPath(_ number: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return "/api/v1/account/numbers/" + (number.addingPercentEncoding(withAllowedCharacters: allowed) ?? number)
    }

    // MARK: Sending

    func uploadPhoto(id: String, data: Data, type: String) async throws {
        var request = makeRequest("PUT", "/api/v1/photos/\(id)", auth: true)
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        _ = try await perform(request, expect: [200, 201, 204])
    }

    /// `machines`, when given, are the only machines of the sender's own
    /// account that receive it; every `to` must then be an own address.
    /// `link`, in place of `to`, is a fax in an iMessage: the secret that opens
    /// it and how many people may print it.
    func sendFax(id: String, to: [String], html: String, photos: [String], machines: [String]? = nil,
                 link: (secret: String, prints: Int)? = nil) async throws -> Sent {
        var body: [String: Any] = ["id": id, "html": html, "photos": photos]
        if let link { body["link"] = ["secret": link.secret, "prints": link.prints] } else { body["to"] = to }
        if let machines { body["machines"] = machines }
        let data = try await send("POST", "/api/v1/faxes", json: body, auth: true, expect: [200, 201, 202])
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let ref = object["ref"] as? String ?? ""
        let count = (object["transmissions"] as? [Any])?.count ?? 0
        return Sent(ref: ref, transmissions: count, recipients: Self.recipients(object["recipients"]))
    }

    static func recipients(_ value: Any?) -> [RecipientResult] {
        ((value as? [[String: Any]]) ?? []).compactMap { r in
            guard let to = r["to"] as? String else { return nil }
            return RecipientResult(to: to, status: (r["status"] as? NSNumber)?.intValue ?? 0, error: r["error"] as? String)
        }
    }

    /// `GET /api/v1/faxes/{id}/report`: the body, or nil for `404` (the fax's records are deleted).
    func report(fax id: String) async throws -> Data? {
        var request = makeRequest("GET", "/api/v1/faxes/\(id)/report", auth: true)
        request.timeoutInterval = 15
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else {
            Log.api.error("GET report -> \(status)")
            throw APIError(status: status, message: Self.message(from: data))
        }
        return data
    }

    /// `GET /api/v1/faxes/{id}/receipts`: the body, or nil for `404` (not
    /// this account's, or gone with the hold). docs/plans/2026-12-20-viewed-printed.md.
    func receipts(fax id: String) async throws -> Data? {
        var request = makeRequest("GET", "/api/v1/faxes/\(id)/receipts", auth: true)
        request.timeoutInterval = 15
        let (data, status) = try await perform(request, expect: [200, 404])
        return status == 404 ? nil : data
    }

    /// `DELETE /api/v1/faxes/{id}`: cancels what the server still holds of
    /// a sent fax and deletes its receipts. True for `200`, false for `404`
    /// (not this account's, or gone); both are done.
    /// docs/plans/2026-12-21-print-and-delete.md.
    func deleteFax(id: String) async throws -> Bool {
        var request = makeRequest("DELETE", "/api/v1/faxes/\(id)", auth: true)
        request.timeoutInterval = 15
        return try await perform(request, expect: [200, 404]).1 == 200
    }

    // MARK: Faxes in messages

    /// The fax and how far it got; the source, without its photos,
    /// is nil once the server has deleted the fax. Throws 404 when it was taken back or has expired.
    func linkedFax(_ fax: FaxMessage) async throws -> (status: FaxMessageStatus, source: FaxSource?) {
        let data = try await perform(linkRequest("GET", fax), expect: [200]).0
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let source = (object?["fax"] as? [String: Any]).map { FaxSource(transmission: $0, photos: []) }
        return (try JSONDecoder().decode(FaxMessageStatus.self, from: data), source)
    }

    func linkedPhoto(_ fax: FaxMessage, index: Int) async throws -> FaxSource.Photo {
        let (data, response) = try await Self.session.data(for: linkRequest("GET", fax, "/photos/\(index)"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw APIError(status: status, message: Self.message(from: data)) }
        return FaxSource.Photo(data: data, type: response.mimeType ?? "image/jpeg")
    }

    /// PRINT: the fax goes to this account's machines. Throws 409 when
    /// everyone who may has printed it.
    func claimLinkedFax(_ fax: FaxMessage) async throws -> FaxMessageStatus {
        try JSONDecoder().decode(FaxMessageStatus.self, from: await perform(linkRequest("POST", fax), expect: [200, 201]).0)
    }

    private func linkRequest(_ method: String, _ fax: FaxMessage, _ path: String = "") -> URLRequest {
        var request = makeRequest(method, "/api/v1/faxes/\(fax.id)/link\(path)", auth: true)
        request.setValue(fax.secret, forHTTPHeaderField: "Facsimile-Secret")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        return request
    }

    // MARK: Receiving

    /// The transmission's raw JSON, or nil for `204`, and this machine's
    /// handle from the `Facsimile-Handle` header every poll response carries.
    func poll(machineID: String, wait: Int = 25) async throws -> (data: Data?, handle: String?) {
        let request = makeRequest("GET", "/v1/machines/\(machineID)/poll?wait=\(wait)", auth: true)
        let (data, response) = try await Self.session.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 || status == 204 else {
            Log.api.error("GET \(request.url?.path ?? "", privacy: .public) -> \(status)")
            throw APIError(status: status, message: Self.message(from: data))
        }
        let handle = Self.handle(fromHeader: http?.value(forHTTPHeaderField: Self.handleHeader))
        return (status == 204 || data.isEmpty ? nil : data, handle)
    }

    static let handleHeader = "Facsimile-Handle"

    /// The header's handle in canonical form, or nil when absent or not a handle.
    static func handle(fromHeader value: String?) -> String? {
        value.flatMap { DeepLink.normalize(handle: $0.trimmingCharacters(in: .whitespaces)) }
    }

    func photo(transmission id: String, index: Int) async throws -> (Data, String?) {
        let request = makeRequest("GET", "/v1/transmissions/\(id)/photos/\(index)", auth: true)
        let (data, response) = try await Self.session.data(for: request)
        let http = response as? HTTPURLResponse
        guard let http, http.statusCode == 200 else {
            throw APIError(status: http?.statusCode ?? 0, message: String(decoding: data.prefix(300), as: UTF8.self))
        }
        return (data, http.value(forHTTPHeaderField: "Content-Type"))
    }

    func confirmPrinted(transmission id: String) async throws {
        _ = try await send("POST", "/v1/transmissions/\(id)/printed", json: nil, auth: true, expect: [200, 204])
    }

    /// Tells the sender the fax was `viewed` or `printed`. False for `404`:
    /// there is no receipt for it here, and never will be.
    func postReceipt(transmission id: String, event: String) async throws -> Bool {
        var request = makeRequest("POST", "/v1/transmissions/\(id)/receipt", auth: true)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["event": event])
        return try await perform(request, expect: [204, 404]).1 == 204
    }

    func reportFailed(transmission id: String, reason: String) async throws {
        _ = try await send("POST", "/v1/transmissions/\(id)/failed", json: ["reason": reason], auth: true, expect: [200, 204])
    }

    // MARK: Push

    /// Gives the server this install's APNs token for the machine, replacing
    /// any earlier one (push plan, decision 2).
    /// `startToken` is the Live Activity push-to-start token; nil forgets
    /// one sent before (live-activities plan, decision 4).
    func putPush(machineID: String, token: String, environment: String, startToken: String? = nil,
                 alerts: Bool = true) async throws {
        var body: [String: Any] = ["platform": "ios", "token": token, "environment": environment, "alerts": alerts]
        if let startToken { body["startToken"] = startToken }
        _ = try await send("PUT", "/v1/machines/\(machineID)/push", json: body, auth: true, expect: [204])
    }

    /// Takes the machine's push token off the server.
    func deletePush(machineID: String) async throws {
        _ = try await send("DELETE", "/v1/machines/\(machineID)/push", json: nil, auth: true, expect: [204])
    }

    // MARK: The e-reader

    /// Approves the pairing a reader is showing `code` for, replacing any
    /// reader before it. 404 "unknown-code", 410 "expired-code".
    func pairReader(machineID: String, code: String) async throws {
        _ = try await send("POST", "/v1/machines/\(machineID)/reader/pair", json: ["code": code], auth: true, expect: [204])
    }

    func removeReader(machineID: String) async throws {
        _ = try await send("DELETE", "/v1/machines/\(machineID)/reader", json: nil, auth: true, expect: [204])
    }

    /// The page the reader shows next. 404 "no-reader" when none is set up.
    func putReaderScreen(machineID: String, bmp: Data) async throws {
        var request = makeRequest("PUT", "/v1/machines/\(machineID)/reader/screen", auth: true)
        request.setValue("image/bmp", forHTTPHeaderField: "Content-Type")
        request.httpBody = bmp
        _ = try await perform(request, expect: [204])
    }

    // MARK: Plumbing

    private func makeRequest(_ method: String, _ path: String, auth: Bool) -> URLRequest {
        // Paths carry their own query, so join as a string.
        let base = server.absoluteString.hasSuffix("/") ? String(server.absoluteString.dropLast()) : server.absoluteString
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = method
        if auth, let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func send(_ method: String, _ path: String, json: [String: Any]?, auth: Bool, expect: Set<Int>) async throws -> Data {
        var request = makeRequest(method, path, auth: auth)
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return try await perform(request, expect: expect).0
    }

    private func perform(_ request: URLRequest, expect: Set<Int>) async throws -> (Data, Int) {
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard expect.contains(status) else {
            Log.api.error("\(request.httpMethod ?? "", privacy: .public) \(request.url?.path ?? "", privacy: .public) -> \(status)")
            throw APIError(status: status, message: Self.message(from: data))
        }
        return (data, status)
    }

    /// The error text from a JSON body `{ "error": … }` or the raw body.
    static func message(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let s = object["error"] as? String { return s }
            if let s = object["message"] as? String { return s }
        }
        let text = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "NO RESPONSE BODY" : text
    }
}
