import Foundation
import Testing
import UserNotifications
@testable import Facsimile

/// Push: the token as the server takes it, the environment read from the
/// provisioning profile, and when the token is sent again (push plan).
struct PushTests {
    /// A profile as iOS embeds it: the property list in plain text inside
    /// a signed message, here stood in for by bytes around it.
    private func profile(aps: String?) -> Data {
        let entitlement = aps.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Name</key><string>Facsimile</string>
        <key>Entitlements</key><dict>\(entitlement)<key>get-task-allow</key><true/></dict>
        </dict></plist>
        """
        return Data([0x30, 0x82, 0x4e, 0x00, 0x06, 0x09]) + Data(plist.utf8) + Data([0xa0, 0x82, 0x0d, 0xff, 0x00])
    }

    @Test func tokenIsLowercaseHex() {
        #expect(Push.hex(Data([0x00, 0x0f, 0xab, 0xff])) == "000fabff")
        #expect(Push.hex(Data()) == "")
    }

    @Test func productionProfileIsProduction() {
        #expect(Push.environment(profile: profile(aps: "production"), simulator: false) == "production")
    }

    @Test func developmentProfileIsSandbox() {
        #expect(Push.environment(profile: profile(aps: "development"), simulator: false) == "sandbox")
    }

    @Test func noProfileOrNoEntitlementIsSandbox() {
        #expect(Push.environment(profile: nil, simulator: true) == "sandbox")
        #expect(Push.environment(profile: profile(aps: nil), simulator: false) == "sandbox")
        #expect(Push.environment(profile: Data("not a profile".utf8), simulator: false) == "sandbox")
        #expect(Push.environment(profile: Data("<?xml no end".utf8), simulator: false) == "sandbox")
    }

    @Test func sentAgainOnlyWhenSomethingChanged() {
        let sent = PushRegistration(machine: "m1", token: "ab", environment: "sandbox")
        #expect(!Push.needsSending(sent, last: sent))
        #expect(Push.needsSending(sent, last: nil))
        var next = sent
        next.token = "cd"
        #expect(Push.needsSending(next, last: sent))
        next = sent
        next.machine = "m2"
        #expect(Push.needsSending(next, last: sent))
        next = sent
        next.environment = "production"
        #expect(Push.needsSending(next, last: sent))
    }

    @Test func removesOnlyTheNotificationsOfThatFax() {
        let delivered: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            ("a", ["ref": "FX-000025", "aps": ["thread-id": "faxes"]]),
            ("b", ["ref": "FX-000026"]),
            ("c", [:]),
            ("d", ["ref": 25]),
            ("e", ["ref": "FX-000025"]),
        ]
        #expect(Push.identifiersToRemove(delivered: delivered, ref: "FX-000025") == ["a", "e"])
        #expect(Push.identifiersToRemove(delivered: delivered, ref: "FX-000099").isEmpty)
        #expect(Push.identifiersToRemove(delivered: [], ref: "FX-000025").isEmpty)
    }

    /// TestFlight and App Store installs have no embedded profile.
    @Test func noProfileOnADeviceIsProduction() {
        #expect(Push.environment(profile: nil, simulator: false) == "production")
    }

    @Test func notificationsShowOnOnlyWhenWantedAndAllowed() {
        #expect(NotificationsSetting.isOn(wanted: true, status: .authorized))
        #expect(!NotificationsSetting.isOn(wanted: false, status: .authorized))
        #expect(!NotificationsSetting.isOn(wanted: true, status: .denied))
        #expect(!NotificationsSetting.isOn(wanted: true, status: .notDetermined))
    }

    @Test func turningOnAsksOnceThenOpensSettings() {
        #expect(NotificationsSetting.turningOn(.notDetermined) == .ask)
        #expect(NotificationsSetting.turningOn(.denied) == .openSettings)
        #expect(NotificationsSetting.turningOn(.authorized) == .none)
    }
}
