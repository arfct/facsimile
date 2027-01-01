import SwiftUI
import Testing
import UserNotifications
@testable import Facsimile

/// iOS aborts the app when a notification delegate's completion handler is
/// called off the main thread, which an `async` method that isn't on the main
/// actor does.
@MainActor
struct NotificationDelegateTests {
    private final class Seen: @unchecked Sendable {
        var onMain: Bool?
    }

    /// Neither class has a public initializer, and the delegate reads neither.
    private func blank<T: NSObject>(_ type: T.Type) throws -> T {
        try #require(class_createInstance(type, 0) as? T)
    }

    private func wait(for seen: Seen) async throws {
        for _ in 0..<100 where seen.onMain == nil { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func aTapIsFinishedOnTheMainThread() async throws {
        let delegate: any UNUserNotificationCenterDelegate = AppDelegate()
        let seen = Seen()
        let done: @Sendable () -> Void = { seen.onMain = Thread.isMainThread }
        delegate.userNotificationCenter?(.current(), didReceive: try blank(UNNotificationResponse.self), withCompletionHandler: done)
        try await wait(for: seen)
        #expect(seen.onMain == true)
    }

    @Test func aNotificationInFrontIsFinishedOnTheMainThread() async throws {
        let delegate: any UNUserNotificationCenterDelegate = AppDelegate()
        let seen = Seen()
        let done: @Sendable (UNNotificationPresentationOptions) -> Void = { _ in seen.onMain = Thread.isMainThread }
        delegate.userNotificationCenter?(.current(), willPresent: try blank(UNNotification.self), withCompletionHandler: done)
        try await wait(for: seen)
        #expect(seen.onMain == true)
    }
}
