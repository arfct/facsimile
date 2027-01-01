import Foundation
import Testing
@testable import Facsimile

/// docs/plans/2026-12-14-linked-numbers.md, "API" and "Apps".
struct LinkedNumbersTests {
    static let json = """
    {
      "sendFrom": "margot@example.com",
      "numbers": [
        { "number": "margot@example.com", "handle": "7K3M9QXA2F", "default": true },
        { "number": "+15105550142", "handle": "Q4N8T2VB6R", "default": false }
      ]
    }
    """

    static func config(account: Account? = nil) -> MachineConfig {
        MachineConfig(server: "http://localhost:8791", name: "N", number: "+15105550142", machineID: "m", token: "t",
                      handle: "Q4N8T2VB6R", account: account)
    }

    @Test func decodesTheAccount() throws {
        let account = try JSONDecoder().decode(Account.self, from: Data(Self.json.utf8))
        #expect(account.sendFrom == "margot@example.com")
        #expect(account.numbers.map(\.number) == ["margot@example.com", "+15105550142"])
        #expect(account.numbers.map(\.handle) == ["7K3M9QXA2F", "Q4N8T2VB6R"])
        #expect(account.numbers.map(\.isDefault) == [true, false])
    }

    @Test func claimResponseCarriesTheAccount() throws {
        let body = #"{"id":"m","token":"t","handle":"Q4N8T2VB6R","sendFrom":"+15105550142","numbers":[{"number":"+15105550142","handle":"Q4N8T2VB6R","default":true}]}"#
        let reg = try JSONDecoder().decode(APIClient.Registration.self, from: Data(body.utf8))
        #expect(reg.account == Account(sendFrom: "+15105550142", numbers: [LinkedNumber(number: "+15105550142", handle: "Q4N8T2VB6R", isDefault: true)]))
        // A server from before linked numbers.
        let old = try JSONDecoder().decode(APIClient.Registration.self, from: Data(#"{"id":"m","token":"t"}"#.utf8))
        #expect(old.account == nil)
    }

    @Test func savedAccountRoundTrips() throws {
        let account = try JSONDecoder().decode(Account.self, from: Data(Self.json.utf8))
        let data = try JSONEncoder().encode(Self.config(account: account))
        #expect(String(decoding: data, as: UTF8.self).contains(#""default":true"#))
        #expect(try JSONDecoder().decode(MachineConfig.self, from: data).account == account)
    }

    @Test func sendsFromTheDefault() throws {
        let account = try JSONDecoder().decode(Account.self, from: Data(Self.json.utf8))
        let config = Self.config(account: account)
        #expect(config.fromNumber == "margot@example.com")
        #expect(config.fromHandle == "7K3M9QXA2F")
        #expect(config.numbers.count == 2)
    }

    @Test func sendsFromTheClaimedNumberWithoutAnAccount() {
        let config = Self.config()
        #expect(config.fromNumber == "+15105550142")
        #expect(config.fromHandle == "Q4N8T2VB6R")
        #expect(config.numbers == [LinkedNumber(number: "+15105550142", handle: "Q4N8T2VB6R", isDefault: true)])
    }

    @Test func configSavedBeforeLinkedNumbersLoads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = FaxStore(root: root)
        let saved = #"{"handle":"Q4N8T2VB6R","machineID":"m","name":"N","number":"+15105550142","server":"http://localhost:8791","token":"t","width":384}"#
        try Data(saved.utf8).write(to: store.configURL)
        let config = try #require(store.loadConfig())
        #expect(config.account == nil)
        #expect(config.isRegistered)
        #expect(config.fromNumber == "+15105550142")
        #expect(config.fromHandle == "Q4N8T2VB6R")
    }

    @Test func numberPathEncodesTheAddress() {
        #expect(APIClient.numberPath("+15105550142") == "/api/v1/account/numbers/%2B15105550142")
        #expect(APIClient.numberPath("margot@example.com") == "/api/v1/account/numbers/margot%40example.com")
    }

    @Test func errorsReadAsTheSheetShowsThem() {
        #expect(AccountFailure.from(APIError(status: 409, message: "last-number")) == .lastNumber)
        #expect(AccountFailure.from(APIError(status: 404, message: "not-found")) == .notFound)
        #expect(AccountFailure.from(APIError(status: 403, message: "code-rejected")) == .claim(.codeRejected))
        #expect(AccountFailure.from(APIError(status: 403, message: "phone-disabled")) == .claim(.phoneDisabled))
        #expect(AccountFailure.from(APIError(status: 503, message: "verification-unavailable")) == .claim(.unavailable))
        #expect(AccountFailure.from(APIError(status: 403, message: "review-only")) == .reviewOnly)
        #expect(AccountFailure.from(APIError(status: 403, message: "unverified")) == .unverified)
        #expect(AccountFailure.lastNumber.errorDescription == "THE ONLY NUMBER CANNOT BE REMOVED.")
    }

    @Test func onlyTheServersOwnRefusalSignsOut() {
        #expect(APIError(status: 401, message: "unauthorized").isSignedOut)
        #expect(!APIError(status: 401, message: "LOG IN TO WI-FI").isSignedOut)
        #expect(!APIError(status: 403, message: "unverified").isSignedOut)
    }
}
