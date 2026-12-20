import Foundation
import UIKit
import UserNotifications

/// What the server was last told to push to: a machine, this install's
/// APNs token and the APNs environment (push plan, decision 2).
struct PushRegistration: Codable, Equatable, Sendable {
    var machine: String
    var token: String
    var environment: String
    /// The Live Activity push-to-start token, when the install has one and a
    /// printer prints faxes (live-activities plan, decision 4).
    var startToken: String? = nil
}

/// The pure parts of push: the token as the server takes it, the APNs
/// environment from the provisioning profile, and whether to send again.
enum Push {
    /// How many transmissions a poll on a printer connect takes at most.
    static let mostOnConnect = 3
    /// How many transmissions a silent push or a background refresh takes at most.
    static let mostInBackground = 5

    /// The device token in lowercase hex, as `PUT /v1/machines/:id/push` takes it.
    static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    /// `production` when the profile's `aps-environment` says so; `sandbox`
    /// when it says `development`, has none, or there is no profile (the
    /// simulator). A profile is a signed message with its property list in
    /// plain text inside.
    static func environment(profile: Data?) -> String {
        guard let profile,
              let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              entitlements["aps-environment"] as? String == "production"
        else { return "sandbox" }
        return "production"
    }

    /// The environment of this build, from its embedded profile.
    static let currentEnvironment: String = {
        let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        return environment(profile: url.flatMap { try? Data(contentsOf: $0) })
    }()

    /// Whether the server needs telling: the machine, token or environment
    /// differs from what was last sent.
    static func needsSending(_ next: PushRegistration, last: PushRegistration?) -> Bool {
        next != last
    }

    /// The delivered notifications to remove once a fax prints: those whose
    /// `ref` key (the server puts the fax's reference there) is `ref`.
    /// Notifications without a `ref`, or another fax's, stay.
    /// The start token to send: only while a printer prints faxes and Live
    /// Activities are on, so no activity waits for nothing.
    static func startToken(_ token: String?, printsFaxes: Bool, activitiesEnabled: Bool) -> String? {
        printsFaxes && activitiesEnabled ? token : nil
    }

    static func identifiersToRemove(delivered: [(identifier: String, userInfo: [AnyHashable: Any])], ref: String) -> [String] {
        delivered.filter { $0.userInfo["ref"] as? String == ref }.map(\.identifier)
    }

    private static let sentKey = "push.sent"

    /// What was last sent, kept in the app's own defaults.
    static var lastSent: PushRegistration? {
        get { UserDefaults.standard.data(forKey: sentKey).flatMap { try? JSONDecoder().decode(PushRegistration.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: sentKey) }
    }
}

/// What a silent push or a background refresh brought, for iOS.
enum BackgroundFetch: Sendable {
    case newData, noData, failed

    var result: UIBackgroundFetchResult {
        switch self {
        case .newData: .newData
        case .noData: .noData
        case .failed: .failed
        }
    }
}

extension Machine {
    /// The token APNs gave this install: kept, and sent when the server
    /// does not have it for this machine yet.
    func pushTokenArrived(_ token: Data) {
        deviceToken = Push.hex(token)
        Task { await syncPush() }
    }

    /// Watches for the Live Activity push-to-start token, and sends it with
    /// the push token when it comes or changes.
    func watchStartTokens() {
        LiveActivities.shared.watchStartTokens { [weak self] token in
            guard let self, self.startToken != token else { return }
            self.startToken = token
            Task { await self.syncPush() }
        }
    }

    /// Sends the push token for the claimed machine unless it was sent already.
    func syncPush() async {
        guard let config, config.isRegistered, let id = config.machineID, let token = deviceToken,
              let client = APIClient(config: config) else { return }
        let next = PushRegistration(machine: id, token: token, environment: Push.currentEnvironment,
                                    startToken: Push.startToken(startToken, printsFaxes: !printer.receivers.isEmpty,
                                                                activitiesEnabled: LiveActivities.shared.enabled))
        guard Push.needsSending(next, last: Push.lastSent) else { return }
        do {
            try await client.putPush(machineID: id, token: token, environment: next.environment, startToken: next.startToken)
            Push.lastSent = next
            Log.machine.info("Sent the push token (\(next.environment, privacy: .public))")
        } catch {
            Log.machine.error("Push token not sent: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Removes the INCOMING FAX alert of a fax that printed, from the lock
    /// screen and Notification Center. Works from the background: it only
    /// needs the notification center, and runs after the print.
    func dismissNotifications(for fax: SavedFax) async {
        guard let ref = fax.ref else { return }
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications().map { ($0.request.identifier, $0.request.content.userInfo) }
        let ids = Push.identifiersToRemove(delivered: delivered, ref: ref)
        guard !ids.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ids)
        Log.machine.info("Removed the notification of \(ref, privacy: .public)")
    }

    /// Takes a machine's push token off the server, with that machine's
    /// token, before the phone lets go of it. A failure is logged.
    func forgetPush(_ old: MachineConfig) async {
        guard old.isRegistered, let id = old.machineID, let client = APIClient(config: old) else { return }
        do {
            try await client.deletePush(machineID: id)
            Log.machine.info("Removed the push token of \(id, privacy: .public)")
        } catch {
            Log.machine.error("Push token not removed: \(error.localizedDescription, privacy: .public)")
        }
        if Push.lastSent?.machine == id { Push.lastSent = nil }
    }

    /// A machine is claimed: ask APNs for the token, and ask once to show
    /// notifications. The token is sent whether or not they are allowed.
    func pushAfterClaim() {
        UIApplication.shared.registerForRemoteNotifications()
        Task { await syncPush() }
        askForNotifications()
    }

    /// Asks to show notifications if the person has not been asked; iOS
    /// shows its question once.
    func askForNotifications() {
        guard config?.isRegistered == true else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            do {
                let allowed = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                Log.machine.info("Notifications \(allowed ? "allowed" : "not allowed", privacy: .public)")
            } catch {
                Log.machine.error("Could not ask for notifications: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
