import Messages
import SwiftUI
import UIKit

/// Messages makes one of these for the drawer and one for each bubble in the
/// thread, all in one process.
@objc(MessagesViewController)
final class MessagesViewController: MSMessagesAppViewController {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    private let made = Date()
    private var fax: FaxMessage?
    private var isMine = true
    /// In the message field, not sent: Messages' remove button is in the corner.
    private var isPending = false
    private var image: UIImage?
    private var problem: String?
    private var status: FaxMessageStatus?
    /// What the button says in place of PRINT, after a press.
    private var notice: String?
    private var composer: Composer?
    private var isStaged = false
    private var drawing: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var claiming: Task<Void, Never>?

    private var client: APIClient? {
        FaxStore.shared.loadConfig().flatMap(APIClient.init(config:)) ?? URL(string: MachineConfig.defaultServer).map { APIClient(server: $0) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func willBecomeActive(with conversation: MSConversation) {
        super.willBecomeActive(with: conversation)
        select(conversation.selectedMessage, in: conversation)
    }

    override func didSelect(_ message: MSMessage, conversation: MSConversation) {
        super.didSelect(message, conversation: conversation)
        select(message, in: conversation)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if targetEnvironment(simulator)
        // A thread opened again keeps the bubble's size and does not ask for it.
        standIn()
        #endif
        load()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        watching?.cancel()
        watching = nil
    }

    override func didTransition(to presentationStyle: MSMessagesAppPresentationStyle) {
        super.didTransition(to: presentationStyle)
        show()
        load()
    }

    /// Messages fills the bubble with this. No alpha, so the thread
    /// shows around the paper.
    override var messageTintColor: UIColor? { UIColor(red: 1, green: 1, blue: 1, alpha: 0) }

    override func contentSizeThatFits(_ size: CGSize) -> CGSize {
        #if targetEnvironment(simulator)
        standIn()
        #endif
        guard let fax = fax ?? FaxMessage(url: activeConversation?.selectedMessage?.url) else {
            Log.messages.error("Bubble offered \(size.width)x\(size.height) and has no fax")
            return size
        }
        let height = BubbleLayout.height(rows: fax.rows, width: size.width)
        Log.messages.info("Bubble offered \(size.width)x\(size.height), wants height \(height)")
        return CGSize(width: size.width, height: height)
    }

    #if targetEnvironment(simulator)
    /// The iOS 27.2 simulator never gives a bubble its conversation: not
    /// `willBecomeActive`, not `activeConversation`, for a bare controller too.
    /// There, a bubble draws the last fax staged, so its shape can be seen.
    /// Never on a phone, where it would hide that a bubble got no message.
    private func standIn() {
        guard presentationStyle == .transcript, fax == nil, activeConversation == nil,
              let url = Self.standInDefaults.url(forKey: Self.standInKey) else { return }
        fax = FaxMessage(url: url)
        isMine = !Self.standInDefaults.bool(forKey: Self.standInReceivedKey)
        image = fax.flatMap(FaxDrawing.kept)
        status = fax.flatMap(FaxDrawing.status)
        Log.messages.info("STAND-IN fax, \(self.image == nil ? "not drawn" : "from cache", privacy: .public) \(Int(Date().timeIntervalSince(self.made) * 1000)) ms after the bubble was made, \(FaxDrawing.footprintMB()) MB")
        show()
        load()
    }

    private static let standInDefaults = UserDefaults(suiteName: "group.com.artifact.facsimile") ?? .standard
    private static let standInKey = "messages.simulator.lastStaged"
    /// Set from outside, to see the other side's bubble.
    private static let standInReceivedKey = "messages.simulator.received"
    #endif

    private func select(_ message: MSMessage?, in conversation: MSConversation) {
        fax = FaxMessage(url: message?.url)
        status = fax.flatMap(FaxDrawing.status)
        problem = nil
        notice = nil
        Log.messages.info("Selected \(self.fax == nil ? "nothing" : "a fax", privacy: .public), style \(self.presentationStyle.rawValue), bounds \(self.view.bounds.width)x\(self.view.bounds.height), message \(message != nil), URL \(message?.url?.absoluteString.count ?? -1) characters")
        // Nil until the message is sent.
        isMine = message.map { $0.senderParticipantIdentifier == conversation.localParticipantIdentifier || $0.isPending } ?? true
        isPending = message?.isPending == true
        image = fax.flatMap(FaxDrawing.kept)
        if image != nil, presentationStyle == .transcript {
            Log.messages.info("Bubble from cache \(Int(Date().timeIntervalSince(self.made) * 1000)) ms after it was made, \(FaxDrawing.footprintMB()) MB")
        }
        show()
        load()
    }

    private func show() {
        let root: AnyView
        if presentationStyle == .transcript {
            guard let fax else { return }
            let isExpired = fax.isExpired()
            let known = status ?? FaxMessageStatus(left: 1)
            let state = isMine ? known.sentLabel(isExpired: isExpired) : known.receivedLabel(isExpired: isExpired)
            root = AnyView(FaxBubble(fax: fax, image: image, problem: problem, state: isPending ? nil : state, button: isMine ? nil : notice ?? "PRINT",
                                     onPrint: { [weak self] in self?.claim(fax) },
                                     onOpen: { [weak self] in self?.requestPresentationStyle(.expanded) }))
        } else if fax != nil {
            root = AnyView(FullFax(image: image, problem: problem))
        } else if presentationStyle == .expanded, !isStaged {
            let composer = composer ?? Composer(content: SharedContent(), isMessage: true)
            self.composer = composer
            root = AnyView(ComposeView(composer: composer, onSend: { [weak self] in self?.stage() },
                                       onDone: { [weak self] in
                                           self?.composer = nil
                                           self?.requestPresentationStyle(.compact)
                                       }))
        } else {
            root = AnyView(MessageTray(isStaged: isStaged, isRegistered: FaxStore.shared.loadConfig()?.isRegistered == true) { [weak self] in
                self?.requestPresentationStyle(.expanded)
            })
        }
        host.safeAreaRegions = presentationStyle == .transcript ? [] : .all
        host.rootView = root
    }

    /// Draws the fax if it has not been, and keeps asking how far it got. The
    /// renderer needs a window.
    private func load() {
        guard let fax, let client, let window = view.window else { return }
        if image == nil, drawing == nil {
            drawing = Task { [weak self] in
                do { self?.image = try await FaxDrawing.image(fax, client: client, in: window) } catch {
                    let isGone = (error as? APIError).map { [404, 410].contains($0.status) } ?? false
                    self?.problem = isGone ? "THIS FAX IS NO LONGER HELD" : "NOT DRAWN"
                    Log.messages.error("Not drawn: \(error.localizedDescription, privacy: .public)")
                }
                self?.drawing = nil
                self?.show()
            }
        }
        guard presentationStyle == .transcript, watching == nil else { return }
        watching = Task { [weak self, isMine] in
            while !Task.isCancelled, !fax.isExpired(), self?.status?.isSettled(isMine: isMine) != true {
                await self?.refresh(fax, client)
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func refresh(_ fax: FaxMessage, _ client: APIClient) async {
        do {
            learn(try await client.linkedFax(fax).status, of: fax)
        } catch let error as APIError where error.status == 404 {
            var gone = status ?? FaxMessageStatus()
            gone.isGone = true
            learn(gone, of: fax)
        } catch {
            Log.messages.error("Status not read: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func learn(_ new: FaxMessageStatus, of fax: FaxMessage) {
        guard new != status, fax == self.fax else { return }
        status = new
        FaxDrawing.keep(new, of: fax)
        show()
    }

    // MARK: Sending

    /// ADD: posts the fax, then puts its bubble in the message field. Staged,
    /// not sent: the person sends it with Messages' own button.
    private func stage() {
        guard let composer, composer.canSend, let config = composer.config, let client, let window = view.window,
              let conversation = activeConversation else { return }
        composer.state = .sending
        let prints = min(32, max(1, conversation.remoteParticipantIdentifiers.count))
        Task {
            var posted: FaxMessage?
            do {
                let content = try composer.outgoing()
                var fax = try await Sender(config: config).post(prints: prints, html: content.html, photos: content.photos)
                posted = fax
                // Drawn from what the others will be given, so its height is theirs.
                guard var source = try await client.linkedFax(fax).source else { throw APIError(status: 410, message: "gone") }
                source.photos = content.photos
                let image = try await FaxDrawing.image(fax, source: source, client: client, in: window)
                fax.rows = Int(image.size.height * image.scale)
                try await conversation.insert(Self.message(fax, image))
                #if targetEnvironment(simulator)
                Self.standInDefaults.set(fax.url, forKey: Self.standInKey)
                #endif
                Log.messages.info("Staged \(fax.id, privacy: .public), \(fax.rows) rows, \(prints) prints")
                self.composer = nil
                isStaged = true
                requestPresentationStyle(.compact)
                show()
            } catch {
                Log.messages.error("Not staged: \(error.localizedDescription, privacy: .public)")
                composer.state = .failed(Sender.isUnverified(error) ? Sender.unverifiedText : "NOT ADDED. \(error.localizedDescription.uppercased())")
                if let posted { await takeBack(posted) }
            }
        }
    }

    private static func message(_ fax: FaxMessage, _ image: UIImage) throws -> MSMessage {
        guard let url = fax.url else { throw CocoaError(.coderInvalidValue) }
        let template = MSMessageTemplateLayout()
        template.image = still(image)
        template.caption = "FAX FROM \(fax.from)"
        let message = MSMessage()
        message.url = url
        message.layout = MSMessageLiveLayout(alternateLayout: template)
        message.summaryText = "Fax from \(fax.from.capitalized)"
        message.accessibilityLabel = message.summaryText
        return message
    }

    override func didStartSending(_ message: MSMessage, conversation: MSConversation) {
        super.didStartSending(message, conversation: conversation)
        isStaged = false
        dismiss()
    }

    override func didCancelSending(_ message: MSMessage, conversation: MSConversation) {
        super.didCancelSending(message, conversation: conversation)
        isStaged = false
        show()
        guard let fax = FaxMessage(url: message.url) else { return }
        Task { await takeBack(fax) }
    }

    /// Taken out of the message field before it was sent: off the server, and
    /// off the roll.
    private func takeBack(_ fax: FaxMessage) async {
        do {
            _ = try await client?.deleteFax(id: fax.id)
            if let copy = FaxStore.shared.listSent().first(where: { $0.id == fax.id }) { FaxStore.shared.removeSent(copy) }
            Log.messages.info("Took back \(fax.id, privacy: .public)")
        } catch {
            Log.messages.error("Not taken back: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The picture shown where the app is not installed: the top of the sheet,
    /// at twice its dots so that it stays sharp. Messages crops a picture
    /// taller than it is wide from both ends, so this one is never taller.
    private static func still(_ image: UIImage) -> UIImage {
        let margin: CGFloat = 16
        let sheet = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let width = sheet.width + 2 * margin
        let size = CGSize(width: width, height: min(width, sheet.height + 2 * margin))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.interpolationQuality = .none
            image.draw(in: CGRect(origin: CGPoint(x: margin, y: margin), size: sheet))
        }
    }

    // MARK: Receiving

    /// PRINT: the server sends the fax to this account's machines, this phone
    /// among them.
    private func claim(_ fax: FaxMessage) {
        guard claiming == nil else { return }
        guard FaxStore.shared.loadConfig()?.isRegistered == true, let client else {
            notice = "SET UP FACSIMILE FIRST"
            show()
            return
        }
        claiming = Task {
            do {
                learn(try await client.claimLinkedFax(fax), of: fax)
            } catch {
                Log.messages.error("Not claimed: \(error.localizedDescription, privacy: .public)")
                notice = "TRY AGAIN"
                if let error = error as? APIError, [404, 409].contains(error.status) { await refresh(fax, client) }
            }
            claiming = nil
            show()
        }
    }
}
