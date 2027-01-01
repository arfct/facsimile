import BackgroundTasks
import SwiftUI
import UserNotifications
import WidgetKit

/// Makes the machine, and with it the printer's Bluetooth central, at
/// launch rather than when a view first asks: iOS relaunches the app in the
/// background to hand back the printer's connection, and the central must
/// exist with its restore identifier by the end of launch. Also takes the
/// push token and the silent push, which can launch the app in the
/// background too (push plan).
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    lazy var machine = Machine()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if let centrals = launchOptions?[.bluetoothCentrals] as? [String] {
            Log.machine.info("Launched to restore Bluetooth: \(centrals.joined(separator: ", "), privacy: .public)")
        }
        FaxRenderer.windowProvider = { AppWindow.find() }
        // The app downloads renderer packages; the share extension only
        // reads the active one.
        RendererUpdates.enabled = true
        _ = machine
        UNUserNotificationCenter.current().delegate = self
        // iOS gives the token on every launch; it is sent only when new.
        if !machine.needsSetup { application.registerForRemoteNotifications() }
        machine.watchStartTokens()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        machine.pushTokenArrived(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Log.machine.error("No push token: \(error.localizedDescription, privacy: .public)")
    }

    /// The silent push: the same work as a background refresh.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await machine.fetchInBackground("Silent push").result
    }

    // These two take a completion handler, not `async`: iOS calls them on the
    // main thread and aborts the app when the handler is called off it, as an
    // `async` method that isn't on the main actor does.

    /// No banner while the app is in front: the roll shows the fax.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])
    }

    /// A tap on the notification opens the app, on the roll.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

/// The window the renderer's web view sits in, under everything the app
/// draws: the key window, any window, or one made on the scene when the app
/// was launched in the background with none.
@MainActor
enum AppWindow {
    private static var own: UIWindow?

    static func find() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let key = scenes.flatMap(\.windows).first(where: \.isKeyWindow) { return key }
        if let any = scenes.flatMap(\.windows).first { return any }
        if let scene = scenes.first {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
            window.isHidden = false
            own = window
            return window
        }
        return nil
    }
}

@main
struct FacsimileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    private var machine: Machine { appDelegate.machine }

    static let refreshTaskID = "com.artifact.facsimile.poll"

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(machine)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                machine.reload()
                machine.setActive(true)
                machine.printPending()
                machine.startPolling()
                machine.printer.checkNetworkPrinters()
                machine.printWaiting()
                machine.endStaleActivities()
                // The start token goes or comes with the printers that
                // print faxes (live-activities plan, decision 4).
                Task { await machine.syncPush() }
                // At launch and on each return: a new renderer package, if
                // a deploy made one.
                let server = machine.config?.server
                Task { await RendererUpdates.check(server: server, reason: "foreground") }
            case .background:
                machine.setActive(false)
                machine.stopPolling()
                Self.scheduleRefresh()
            default:
                machine.setActive(false)
            }
        }
        .backgroundTask(.appRefresh(Self.refreshTaskID)) {
            // Ask for the next refresh, then a short poll. A fax that came
            // prints if the printer is connected or connects in the
            // refresh's time; otherwise it stays unprinted for the next
            // connect. A silent push does the same.
            await Self.scheduleRefresh()
            _ = await machine.fetchInBackground("Background refresh")
            await RendererUpdates.check(server: await machine.config?.server, reason: "background refresh")
        }
    }

    @MainActor
    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Log.machine.error("Could not schedule refresh: \(error.localizedDescription, privacy: .public)")
        }
    }
}

struct RootView: View {
    @Environment(Machine.self) private var machine
    @State private var showSetup = false
    /// The FAX sheet, with the recipient it opens on (from the add sheet or
    /// REPLY), or nil for the last recipient.
    @State private var composing: ComposeRequest?
    /// Faxes that were not sent, to open again.
    @State private var failed: [ComposeRequest] = []
    /// SEND was pressed and the FAX view is still closing.
    @State private var closing = false
    /// The link the add sheet is showing.
    @State private var adding: DeepLink?
    /// A link opened before setup, kept until the machine is claimed.
    @State private var pendingLink: DeepLink?
    /// What to do once the add sheet has gone: FAX opens the FAX sheet.
    @State private var afterAdd: Recipient?
    /// The reader code a link asks to pair (reader-pairing plan).
    @State private var pairing: ReaderCode?
    @State private var debugStarted = false

    var body: some View {
        RollView(
            onSetup: { showSetup = true },
            onCompose: { compose(to: nil) },
            onReply: { compose(to: $0) },
            onAddSender: { open($0) },
            onForward: { forward($0) },
            onSendAgain: { sendAgain($0) }
        )
            .sheet(isPresented: $showSetup, onDismiss: {
                openPendingLink()
                reopenFailed()
            }) {
                #if DEBUG
                SetupView(drive: DebugHooks.setupDrive(machine: machine), openPage: DebugHooks.opensPage(machine: machine))
                #else
                SetupView()
                #endif
            }
            .fullScreenCover(item: $composing, onDismiss: {
                closing = false
                reopenFailed()
            }) { request in
                ComposeView(composer: request.composer, onSend: { send(request) }) { composing = nil }
            }
            .sheet(item: $adding, onDismiss: {
                if let r = afterAdd {
                    afterAdd = nil
                    compose(to: r)
                }
                reopenFailed()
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
            .sheet(item: $pairing, onDismiss: reopenFailed) { code in
                ReaderPairView(
                    code: code,
                    onSetup: {
                        pairing = nil
                        Task {
                            try? await Task.sleep(for: .milliseconds(500))
                            showSetup = true
                        }
                    },
                    onDone: { pairing = nil }
                )
            }
            .onOpenURL { openURL($0) }
            .onChange(of: machine.config?.isRegistered == true) { _, registered in
                if registered, !showSetup { openPendingLink() }
            }
            .onChange(of: machine.signedOut) { _, out in
                if out, composing == nil, adding == nil, pairing == nil { showSetup = true }
            }
            .task {
                guard !debugStarted else { return }
                debugStarted = true
                #if DEBUG
                await DebugHooks.run(machine: machine, showSetup: { showSetup = true }, showCompose: { compose(to: nil) },
                                     showPrinter: { showSetup = true }, openLink: { openURL($0) }, sendAgain: { sendAgain($0) },
                                     forward: { forward($0) })
                #endif
                var skip = false
                #if DEBUG
                skip = DebugHooks.env["FACSIMILE_SKIP_SETUP"] == "1"
                #endif
                if machine.needsSetup, !skip, composing == nil, adding == nil, pairing == nil { showSetup = true }
                machine.startPolling()
            }
    }

    /// What the FAX sheet opens with: nothing, or in a debug build the
    /// sample photos of `FACSIMILE_COMPOSE_PHOTOS`.
    private static var composeContent: SharedContent {
        #if DEBUG
        DebugHooks.composeContent()
        #else
        SharedContent()
        #endif
    }

    private func compose(to recipient: Recipient?, attachment: FaxAttachment? = nil) {
        composing = ComposeRequest(composer: Composer(content: Self.composeContent, attachment: attachment, recipient: recipient,
                                                      phone: machine, activities: LiveActivities.shared))
    }

    /// SEND: the FAX view closes at once, to the sound of the number being
    /// dialled, and the fax comes out of the slot in SENT once it has gone.
    /// One that does not go opens again as it was, with what went wrong.
    private func send(_ request: ComposeRequest) {
        closing = true
        composing = nil
        let app = UIApplication.shared
        var background = UIBackgroundTaskIdentifier.invalid
        func end() {
            app.endBackgroundTask(background)
            background = .invalid
        }
        background = app.beginBackgroundTask(withName: "send") { MainActor.assumeIsolated { end() } }
        Task {
            await request.composer.send()
            switch request.composer.state {
            case .failed:
                failed.append(request)
                reopenFailed()
            case .sent(let ref): await machine.showSent(ref: ref)
            default: break
            }
            end()
        }
    }

    /// Opens a fax that was not sent, unless something else is open.
    private func reopenFailed() {
        guard composing == nil, !closing, !showSetup, adding == nil, pairing == nil, let request = failed.first else { return }
        failed.removeFirst()
        composing = request
    }

    /// The FAX sheet with a received fax attached, to nobody yet.
    private func forward(_ fax: SavedFax) {
        guard let source = machine.store.source(id: fax.id) else {
            Log.machine.error("Fax \(fax.id, privacy: .public) has no source to forward")
            return
        }
        compose(to: nil, attachment: FaxAttachment(.forward, source: source))
    }

    /// The FAX sheet with a sent fax attached, to its first recipient.
    private func sendAgain(_ fax: SentFax) {
        guard let source = machine.store.sentSource(fax) else {
            Log.machine.error("Sent \(fax.id, privacy: .public) has no source to send again")
            return
        }
        compose(to: fax.recipients.first?.recipient, attachment: FaxAttachment(source: source))
    }

    /// A link to a person or to a reader's code; anything else is ignored.
    private func openURL(_ url: URL) {
        if let code = ReaderCode.parse(url) {
            Log.machine.info("Link to pair a reader")
            openPairing(code)
        } else if let link = DeepLink.parse(url) {
            Log.machine.info("Link to \(link.handle, privacy: .public)")
            open(link)
        } else {
            Log.machine.info("Ignored link \(url.absoluteString, privacy: .public)")
        }
    }

    /// Asks to pair a reader. Unclaimed, the sheet says to finish setup, so
    /// unlike a person's link the code is not kept: it expires in minutes.
    private func openPairing(_ code: ReaderCode) {
        composing = nil
        adding = nil
        guard showSetup else {
            pairing = code
            return
        }
        // The E-READER page may be open under the camera: close setup first.
        showSetup = false
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            pairing = code
        }
    }

    /// Shows the add sheet for a link, or keeps it until setup is done.
    private func open(_ link: DeepLink) {
        if machine.needsSetup {
            pendingLink = link
            Log.machine.info("Link kept until setup")
            return
        }
        composing = nil
        adding = link
    }

    private func openPendingLink() {
        guard let link = pendingLink, !machine.needsSetup else { return }
        pendingLink = nil
        Task {
            // Let the setup sheet finish going before the next comes up.
            try? await Task.sleep(for: .milliseconds(500))
            adding = link
        }
    }
}

/// One opening of the FAX view. It keeps what was written, so a fax that was
/// not sent opens again as it was.
struct ComposeRequest: Identifiable {
    let id = UUID()
    let composer: Composer
}
