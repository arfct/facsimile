import BackgroundTasks
import SwiftUI
import WidgetKit

@main
struct FacsimileApp: App {
    @State private var station = Station()
    @Environment(\.scenePhase) private var scenePhase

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
            // One poll, a short one, then ask for the next refresh.
            await Self.scheduleRefresh()
            do {
                let got = try await station.pollOnce(wait: 5)
                Log.station.info("Background refresh polled; transmission \(got)")
            } catch {
                Log.station.error("Background refresh poll failed: \(error.localizedDescription, privacy: .public)")
            }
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
    @State private var setupOpensPrinter = false
    @State private var showCompose = false
    @State private var debugStarted = false

    var body: some View {
        RollView(onSetup: { showSetup = true }, onCompose: { showCompose = true })
            .sheet(isPresented: $showSetup) {
                #if DEBUG
                SetupView(drive: DebugHooks.setupDrive(station: station), openPrinter: setupOpensPrinter)
                #else
                SetupView()
                #endif
            }
            .sheet(isPresented: $showCompose) {
                ComposeView(composer: Composer(content: SharedContent())) { showCompose = false }
            }
            .task {
                guard !debugStarted else { return }
                debugStarted = true
                #if DEBUG
                await DebugHooks.run(station: station, showSetup: { showSetup = true }, showCompose: { showCompose = true },
                                    showPrinter: { setupOpensPrinter = true; showSetup = true })
                #endif
                var skip = false
                #if DEBUG
                skip = DebugHooks.env["FACSIMILE_SKIP_SETUP"] == "1"
                #endif
                if station.needsSetup, !skip, !showCompose { showSetup = true }
                station.startPolling()
            }
    }
}
