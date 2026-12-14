import Foundation

/// Puts the Facsimile plugin on a CrossPoint reader through its file-transfer
/// web server (CrossPoint's docs/webserver-endpoints.md): /plugins/facsimile/
/// with device.json and README.md from crosspoint/plugin/ in this repo,
/// bundled as `plugin`, and a config.json holding the server and the
/// reader's token.
struct ReaderInstaller: Sendable {
    var host: String

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    /// The reader at `host`: an address such as 10.0.5.20 or 10.0.5.20:8080,
    /// or a `.local` name, on this Wi-Fi network only. ATS's
    /// NSAllowsLocalNetworking lets plain HTTP reach these.
    var base: URL? {
        guard let e = ReaderNet.parse(host), Self.isAllowed(e.host) else { return nil }
        return e.url
    }

    /// Debug builds also take this Mac's loopback, for a stand-in file server in the Simulator.
    static func isAllowed(_ host: String) -> Bool {
        #if DEBUG
        if host == "localhost" || host == "127.0.0.1" { return true }
        #endif
        return ReaderNet.isAllowedHost(host)
    }

    static func config(server: String, token: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["server": server, "token": token], options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func bundledFiles() throws -> [(String, Data)] {
        guard let folder = Bundle.main.url(forResource: "plugin", withExtension: nil) else {
            throw Failure(message: "PLUGIN FILES MISSING FROM THE APP")
        }
        return try ["device.json", "README.md"].map { ($0, try Data(contentsOf: folder.appendingPathComponent($0))) }
    }

    func install(server: String, token: String) async throws {
        guard let e = ReaderNet.parse(host) else { throw Failure(message: "WRITE THE READER'S ADDRESS.") }
        guard Self.isAllowed(e.host), let base else {
            throw Failure(message: "THE READER IS ON THIS WI-FI NETWORK: USE THE ADDRESS ON ITS SCREEN.")
        }
        try await mkdir(base, name: "plugins", in: "/")
        try await mkdir(base, name: "facsimile", in: "/plugins")
        var files = try Self.bundledFiles()
        files.append(("config.json", try Self.config(server: server, token: token)))
        for (name, data) in files {
            try await upload(base, name: name, data: data, to: "/plugins/facsimile")
        }
    }

    /// 400 is a folder that is already there.
    private func mkdir(_ base: URL, name: String, in parent: String) async throws {
        var request = URLRequest(url: base.appendingPathComponent("mkdir"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "path", value: parent)]
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        let status = try await send(request)
        guard (200..<300).contains(status) || status == 400 else {
            throw Failure(message: "THE READER ANSWERED \(status) TO MKDIR \(parent)/\(name)")
        }
    }

    private func upload(_ base: URL, name: String, data: Data, to path: String) async throws {
        var url = URLComponents(url: base.appendingPathComponent("upload"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "path", value: path), URLQueryItem(name: "overwrite", value: "1")]
        let boundary = "facsimile-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url.url!)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let status = try await send(request)
        guard (200..<300).contains(status) else {
            throw Failure(message: "THE READER ANSWERED \(status) TO \(name)")
        }
    }

    private func send(_ request: URLRequest) async throws -> Int {
        do {
            let (_, response) = try await Self.session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            throw Failure(message: "NO READER AT \((ReaderNet.parse(host)?.text ?? host).uppercased()). IS FILE TRANSFER OPEN ON THE SAME WI-FI?")
        }
    }
}
