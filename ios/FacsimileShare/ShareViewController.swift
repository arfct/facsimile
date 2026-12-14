import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share extension: reads what was shared, shows `ComposeView`.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        Log.share.info("Share sheet opened; contacts access \(ContactsAccess.current.logName, privacy: .public)")
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { @MainActor [weak self] in
            guard let self else { return }
            let content = await Self.read(items)
            Log.share.info("Shared: text \(content.text != nil), url \(content.url != nil), \(content.images.count) images")
            let composer = Composer(content: content)
            let host = UIHostingController(rootView: ComposeView(composer: composer) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            })
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }

    private static func read(_ items: [NSExtensionItem]) async -> SharedContent {
        var content = SharedContent()
        var texts: [String] = []
        for item in items {
            if let s = item.attributedContentText?.string, !s.isEmpty { texts.append(s) }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let image = await loadImage(provider) { content.photos.append(.init(image: image)) }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(provider) {
                        if url.isFileURL, let text = try? String(contentsOf: url, encoding: .utf8) {
                            texts.append(text)
                        } else {
                            content.url = url
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let s = await loadText(provider) { texts.append(s) }
                }
            }
        }
        var seen = Set<String>()
        let unique = texts.filter { seen.insert($0).inserted }
        content.text = unique.isEmpty ? nil : unique.joined(separator: "\n\n")
        return content
    }

    private static func loadImage(_ provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { c in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                c.resume(returning: data.flatMap { ImageScaler.thumbnail($0) })
            }
        }
    }

    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { c in
            _ = provider.loadObject(ofClass: String.self) { s, _ in c.resume(returning: s) }
        }
    }
}
