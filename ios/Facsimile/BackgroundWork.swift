import UIKit

/// A stretch of work that should finish if the app goes to the background
/// or was woken there (by the printer connecting): asks iOS for background
/// time from `begin` until `end`. Ending twice, or without beginning, is fine.
@MainActor
final class BackgroundWork {
    private let name: String
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        self.name = name
    }

    func begin() {
        guard id == .invalid else { return }
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                Log.station.info("Background time ran out: \(self?.name ?? "-", privacy: .public)")
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
