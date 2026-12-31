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
    private var image: UIImage?
    private var failed = false
    private var samples: [String: UIImage] = [:]
    private var still = false
    private var problem: String?
    private var work: Task<Void, Never>?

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

    override func didTransition(to presentationStyle: MSMessagesAppPresentationStyle) {
        super.didTransition(to: presentationStyle)
        show()
        load()
    }

    /// Messages fills the bubble with this. No alpha, so only the paper and
    /// the slot show against the thread.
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
        Log.messages.info("Selected \(self.fax == nil ? "nothing" : "a fax", privacy: .public), style \(self.presentationStyle.rawValue), bounds \(self.view.bounds.width)x\(self.view.bounds.height), message \(message != nil), URL \(message?.url?.absoluteString.count ?? -1) characters")
        // Nil until the message is sent.
        isMine = message.map { $0.senderParticipantIdentifier == conversation.localParticipantIdentifier || $0.isPending } ?? true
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
            root = AnyView(FaxBubble(fax: fax, image: image, failed: failed, isMine: isMine,
                                     isKept: FaxStore.shared.contains(id: fax.key),
                                     onPrint: { [weak self] in self?.keep(fax) },
                                     onOpen: { [weak self] in self?.requestPresentationStyle(.expanded) }))
        } else if fax != nil {
            root = AnyView(FullFax(image: image))
        } else {
            let still = Binding(get: { [weak self] in self?.still ?? false }, set: { [weak self] in self?.still = $0; self?.show() })
            root = AnyView(SampleTray(images: samples, problem: problem, still: still) { [weak self] in self?.send($0) })
        }
        host.safeAreaRegions = presentationStyle == .transcript ? [] : .all
        host.rootView = root
    }

    /// Draws what this controller shows and has not: the renderer needs a window.
    private func load() {
        guard work == nil, let window = view.window else { return }
        if fax != nil, image != nil { return }
        if fax == nil, presentationStyle == .transcript || samples.count == FaxMessage.samples().count { return }
        work = Task { [weak self] in
            defer { self?.work = nil }
            if let fax = self?.fax {
                do { self?.image = try await FaxDrawing.image(fax, in: window) } catch {
                    self?.failed = true
                    Log.messages.error("Not drawn: \(error.localizedDescription, privacy: .public)")
                }
                self?.show()
            } else {
                for sample in FaxMessage.samples() {
                    var fax = sample.fax
                    // One drawing of each for the tray, whenever it opens.
                    fax.date = Calendar.current.startOfDay(for: Date())
                    self?.samples[sample.label] = try? await FaxDrawing.image(fax, in: window)
                    self?.show()
                }
            }
        }
    }

    // MARK: Sending

    private func send(_ fax: FaxMessage) {
        guard let conversation = activeConversation, let window = view.window else { return }
        Task {
            do {
                let image = try await FaxDrawing.image(fax, in: window)
                guard let url = fax.url else { throw CocoaError(.coderInvalidValue) }
                let template = MSMessageTemplateLayout()
                template.image = Self.still(image)
                template.caption = "FAX FOR \(fax.to)"
                let message = MSMessage()
                message.url = url
                message.layout = still ? template : MSMessageLiveLayout(alternateLayout: template)
                message.summaryText = "Fax for \(fax.to.capitalized)"
                message.accessibilityLabel = "Fax from \(fax.from.capitalized) to \(fax.to.capitalized)"
                // Staged, not sent: the person sends it with Messages' own button.
                try await conversation.insert(message)
                #if targetEnvironment(simulator)
                Self.standInDefaults.set(url, forKey: Self.standInKey)
                #endif
                Log.messages.info("Staged a \(url.absoluteString.count)-character URL, \(fax.rows) rows")
                dismiss()
            } catch {
                problem = "NOT ADDED. \(error.localizedDescription.uppercased())"
                Log.messages.error("Not staged: \(error.localizedDescription, privacy: .public)")
                show()
            }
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

    /// PRINT on a received bubble. PROTOTYPE: it goes on the app's roll, not to
    /// a printer.
    private func keep(_ fax: FaxMessage) {
        guard let png = image?.pngData() else { return }
        do {
            try FaxStore.shared.saveFax(id: fax.key, png: png, width: FaxMessage.dots, height: fax.rows, ref: nil,
                                        from: Party(name: fax.from), date: ISO8601DateFormatter().string(from: fax.date))
            Log.messages.info("Kept on the roll")
        } catch {
            Log.messages.error("Not kept: \(error.localizedDescription, privacy: .public)")
        }
        show()
    }
}
