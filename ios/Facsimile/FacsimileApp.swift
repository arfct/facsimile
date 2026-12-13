import BackgroundTasks
import SwiftUI
import WidgetKit

/// Makes the station, and with it the printer's Bluetooth central, at
/// launch rather than when a view first asks: iOS relaunches the app in the
/// background to hand back the printer's connection, and the central must
/// exist with its restore identifier by the end of launch.
final class AppDelegate: NSObject, UIApplicationDelegate {
    lazy var station = Station()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if let centrals = launchOptions?[.bluetoothCentrals] as? [String] {
            Log.station.info("Launched to restore Bluetooth: \(centrals.joined(separator: ", "), privacy: .public)")
        }
        _ = station
        return true
    }
}

@main
struct FacsimileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    private var station: Station { appDelegate.station }

    static let refreshTaskID = "com.artifact.facsimile.poll"

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(station)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                station.reload()
                station.startPolling()
            case .background:
                station.stopPolling()
                Self.scheduleRefresh()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(Self.refreshTaskID)) {
            // One poll, a short one, then ask for the next refresh. A fax
            // that came prints if the printer is connected or connects in
            // the refresh's time; otherwise it stays unprinted for the next
            // connect.
            let start = Date()
            await Self.scheduleRefresh()
            do {
                let got = try await station.pollOnce(wait: 5)
                Log.station.info("Background refresh polled; transmission \(got)")
            } catch {
                Log.station.error("Background refresh poll failed: \(error.localizedDescription, privacy: .public)")
            }
            await station.finishPrinting(by: start.addingTimeInterval(25))
        }
    }

    @MainActor
    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Log.station.error("Could not schedule refresh: \(error.localizedDescription, privacy: .public)")
        }
    }
}

struct RootView: View {
    @Environment(Station.self) private var station
    @State private var showSetup = false
    /// The FAX sheet, with the recipient it opens on (from the add sheet or
    /// REPLY), or nil for the last recipient.
    @State private var composing: ComposeRequest?
    /// The link the add sheet is showing.
    @State private var adding: DeepLink?
    /// A link opened before setup, kept until the station is claimed.
    @State private var pendingLink: DeepLink?
    /// What to do once the add sheet has gone: FAX opens the FAX sheet.
    @State private var afterAdd: Recipient?
    @State private var debugStarted = false

    var body: some View {
        RollView(
            onSetup: { showSetup = true },
            onCompose: { compose(to: nil) },
            onReply: { compose(to: $0) },
            onAddSender: { open($0) }
        )
            .sheet(isPresented: $showSetup, onDismiss: openPendingLink) {
                #if DEBUG
                SetupView(drive: DebugHooks.setupDrive(station: station), openPrinter: DebugHooks.opensPrinter)
                #else
                SetupView()
                #endif
            }
            .sheet(item: $composing) { request in
                ComposeView(composer: Composer(content: SharedContent(), recipient: request.recipient)) { composing = nil }
            }
            .sheet(item: $adding, onDismiss: {
                if let r = afterAdd {
                    afterAdd = nil
                    compose(to: r)
                }
            }) { link in
                AddPersonView(
                    link: link,
                    onAdd: { _ in adding = nil },
                    onFax: { person in
                        afterAdd = person.recipient
                        adding = nil
                    },
                    onCancel: { adding = nil }
                )
            }
            .onOpenURL { url in
                guard let link = DeepLink.parse(url) else {
                    Log.station.info("Ignored link \(url.absoluteString, privacy: .public)")
                    return
                }
                Log.station.info("Link to \(link.handle, privacy: .public)")
                open(link)
            }
            .onChange(of: station.config?.isRegistered == true) { _, registered in
                if registered, !showSetup { openPendingLink() }
            }
            .task {
                guard !debugStarted else { return }
                debugStarted = true
                #if DEBUG
                await DebugHooks.run(station: station, showSetup: { showSetup = true }, showCompose: { compose(to: nil) },
                                     showPrinter: { showSetup = true })
                #endif
                var skip = false
                #if DEBUG
                skip = DebugHooks.env["FACSIMILE_SKIP_SETUP"] == "1"
                #endif
                if station.needsSetup, !skip, composing == nil, adding == nil { showSetup = true }
                station.startPolling()
            }
    }

    private func compose(to recipient: Recipient?) {
        composing = ComposeRequest(recipient: recipient)
    }

    /// Shows the add sheet for a link, or keeps it until setup is done.
    private func open(_ link: DeepLink) {
        if station.needsSetup {
            pendingLink = link
            Log.station.info("Link kept until setup")
            return
        }
        composing = nil
        adding = link
    }

    private func openPendingLink() {
        guard let link = pendingLink, !station.needsSetup else { return }
        pendingLink = nil
        Task {
            // Let the setup sheet finish going before the next comes up.
            try? await Task.sleep(for: .milliseconds(500))
            adding = link
        }
    }
}

/// One opening of the FAX sheet.
struct ComposeRequest: Identifiable {
    let id = UUID()
    var recipient: Recipient?
}
