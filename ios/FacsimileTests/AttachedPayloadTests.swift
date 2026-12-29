import Foundation
import Testing
@testable import Facsimile

/// docs/fixtures/forward, which the Android and server tests read as well.
struct AttachedPayloadTests {
    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/fixtures/forward")

    static let names: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        .filter { $0.hasSuffix(".json") }.sorted()

    @Test func hasTheFixtures() {
        #expect(Self.names.count >= 18)
    }

    @Test(arguments: names)
    func buildsTheFixture(_ name: String) throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent(name))
        let fixture = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let transmission = try #require(fixture["transmission"] as? [String: Any])
        let kind = try #require(AttachedPayload.Kind(rawValue: fixture["kind"] as? String ?? ""))
        let zone = try #require(TimeZone(identifier: fixture["timeZone"] as? String ?? ""))
        let expected = try #require(fixture["expected"] as? [String: Any])
        var cover: AttachedPayload.Cover?
        if let c = fixture["cover"] as? [String: Any] {
            cover = AttachedPayload.Cover(html: try #require(c["html"] as? String), photos: try #require(c["photos"] as? Int))
        }
        func build() throws -> AttachedPayload.Result {
            try AttachedPayload.build(kind, transmission: transmission, photos: transmission["photos"] as? Int ?? 0,
                                      cover: cover, timeZone: zone)
        }
        if let error = expected["error"] as? String {
            let failure: AttachedPayload.Failure = error == "coverTooLarge" ? .coverTooLarge : .attachedTooLarge
            #expect(throws: failure) { try build() }
            return
        }
        let result = try build()
        let html = try #require(expected["html"] as? String)
        #expect(result.html == html)
        #expect(result.pages == expected["pages"] as? Int)
        let photos = try #require(expected["photos"] as? [[String: Any]]).map { p -> AttachedPayload.Photo? in
            guard let n = p["index"] as? Int else { return nil }
            return p["from"] as? String == "cover" ? .cover(n) : .attached(n)
        }
        #expect(result.photos.map(Optional.some) == photos)
    }
}
