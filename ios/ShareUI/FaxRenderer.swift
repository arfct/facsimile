import Foundation
import UIKit
import WebKit

/// Draws a transmission with the renderer page bundled from `server/public/`
/// (plan, "The renderer"), in a web view kept in a window under everything
/// else, and returns the sheet as a thresholded 1-bit bitmap, one pixel per
/// CSS pixel.
///
/// It lives in ShareUI so the share extension draws its cover previews with
/// the same code (and the same bundled page) as the app draws faxes. It does
/// not reach for `UIApplication.shared`, which an extension may not use: the
/// app sets `windowProvider` at launch, and a caller with a view of its own
/// (the compose sheet's preview) passes that view's window.
@MainActor
final class FaxRenderer: NSObject {
    static let shared = FaxRenderer()

    enum Failure: LocalizedError {
        case noPage
        case noWindow
        case load(String)
        case script(String)
        case badSize
        case snapshot(String)
        case encode

        var errorDescription: String? {
            switch self {
            case .noPage: "renderer page missing from the app bundle"
            case .noWindow: "no window to render in"
            case .load(let s): "renderer page did not load: \(s)"
            case .script(let s): "render() failed: \(s)"
            case .badSize: "render() returned no usable size"
            case .snapshot(let s): "snapshot failed: \(s)"
            case .encode: "PNG encoding failed"
            }
        }
    }

    struct Result: Sendable {
        var bitmap: Threshold.Bitmap
        var png: Data
        /// Where the sheet's editable parts are, when asked for.
        var fields: SheetFields?
    }

    /// The active package's folder (`RendererPackage`), or the bundle's
    /// `public` folder, and its renderer page.
    static var publicFolder: URL? { RendererPackage.activeFolder }

    static var pageURL: URL? {
        publicFolder?.appendingPathComponent("render/index.html")
    }

    /// The window to draw in when a caller passes none. The app sets it at
    /// launch; the share extension leaves it nil and passes its own window.
    static var windowProvider: (@MainActor () -> UIWindow?)?

    private var webView: WKWebView?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Renders one transmission. Calls are served one at a time.
    /// `window`, when given, holds the web view instead of `windowProvider`'s.
    /// With `fields`, the result says where the sheet's slots are, for the
    /// compose sheet's inline fields.
    func render(transmission: [String: Any], photos: [String], dots: Int = 384, timeout: Duration = .seconds(20),
                in window: UIWindow? = nil, fields wantsFields: Bool = false) async throws -> Result {
        await acquire()
        defer { release() }
        let started = Date()
        let webView = try makeWebView(width: dots, in: window)
        try await load(webView)

        let options: [String: Any] = ["dots": dots, "photos": photos]
        let value: Any?
        do {
            value = try await webView.callAsyncJavaScript(
                "return await window.facsimile.render(transmission, options);",
                arguments: ["transmission": transmission, "options": options],
                in: nil, contentWorld: .page)
        } catch {
            throw Failure.script(Self.describe(error))
        }
        let size = value as? [String: Any]
        let width = (size?["width"] as? NSNumber)?.intValue ?? dots
        guard let height = (size?["height"] as? NSNumber)?.intValue, height > 0, width > 0 else {
            throw Failure.badSize
        }
        if width != dots {
            Log.render.error("render() returned width \(width), asked for \(dots)")
        }

        var fields: SheetFields?
        if wantsFields {
            do {
                let json = try await webView.callAsyncJavaScript(SheetFields.script, arguments: [:], in: nil, contentWorld: .page)
                fields = (json as? String).flatMap(SheetFields.decode)
            } catch {
                Log.render.error("Sheet fields not read: \(Self.describe(error), privacy: .public)")
            }
        }

        // Size the view to the sheet so the whole document is laid out, then
        // capture at one image pixel per CSS pixel.
        webView.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        webView.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(80))

        // Capture at the screen's scale (no snapshotWidth): WebKit's own
        // downscale to one pixel per CSS pixel greys out strokes thinner than
        // a pixel, which the cut at 128 then drops ("RLAD AND KLEP").
        // Threshold.bitmap averages each block of pixels into a dot instead.
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        config.afterScreenUpdates = true
        let shot: UIImage
        do {
            shot = try await webView.takeSnapshot(configuration: config)
        } catch {
            throw Failure.snapshot(Self.describe(error))
        }
        guard let cg = shot.cgImage else { throw Failure.snapshot("no CGImage") }
        guard let bitmap = Threshold.bitmap(from: cg, width: width, height: height),
              let png = Threshold.png(bitmap)
        else { throw Failure.encode }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        Log.render.info("Rendered \(width)x\(height) from a \(cg.width)x\(cg.height) capture in \(ms) ms")
        return Result(bitmap: bitmap, png: png, fields: fields)
    }

    /// Runs `script` (an async function body) in the loaded renderer page.
    /// Debug builds use it to read the page's built-in samples.
    func evaluate(_ script: String) async throws -> Any? {
        await acquire()
        defer { release() }
        let webView = try makeWebView(width: 384)
        try await load(webView)
        do {
            return try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        } catch {
            throw Failure.script(Self.describe(error))
        }
    }

    // MARK: Web view

    private func makeWebView(width: Int, in window: UIWindow? = nil) throws -> WKWebView {
        guard let holder = window ?? Self.windowProvider?() else { throw Failure.noWindow }
        webView?.removeFromSuperview()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: "facsimile")
        configuration.suppressesIncrementalRendering = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: CGFloat(width), height: 800), configuration: configuration)
        view.isOpaque = true
        view.backgroundColor = .white
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.isScrollEnabled = false
        // iOS 26 fades and blurs a scroll view's content under its top and
        // bottom edges, and the snapshot includes it: the sheet's first lines
        // (the timestamp line, the stamp's "FAX FOR") came out grey and were
        // cut to nothing.
        if #available(iOS 26.0, *) {
            view.scrollView.topEdgeEffect.isHidden = true
            view.scrollView.bottomEdgeEffect.isHidden = true
            view.scrollView.leftEdgeEffect.isHidden = true
            view.scrollView.rightEdgeEffect.isHidden = true
        }
        view.navigationDelegate = self
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        #if DEBUG
        view.isInspectable = true
        #endif
        // Under everything the app draws: out of sight, but in a window, so
        // WebKit lays out and paints it.
        holder.insertSubview(view, at: 0)
        webView = view
        return view
    }

    private func load(_ webView: WKWebView) async throws {
        guard let page = Self.pageURL, let folder = Self.publicFolder,
              FileManager.default.fileExists(atPath: page.path)
        else { throw Failure.noPage }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loadContinuation = c
            webView.loadFileURL(page, allowingReadAccessTo: folder)
        }
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if let message = ns.userInfo["WKJavaScriptExceptionMessage"] as? String { return message }
        return ns.localizedDescription
    }

    // MARK: One at a time

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

extension FaxRenderer: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadContinuation?.resume()
        loadContinuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadContinuation?.resume(throwing: Failure.load(error.localizedDescription))
        loadContinuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadContinuation?.resume(throwing: Failure.load(error.localizedDescription))
        loadContinuation = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.render.error("Web content process ended")
        loadContinuation?.resume(throwing: Failure.load("web content process ended"))
        loadContinuation = nil
    }
}

extension FaxRenderer: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // The page posts { width, height } here as well; render() uses the
        // promise's value, so this only logs it.
        if let body = message.body as? [String: Any] {
            Log.render.debug("Page posted \(String(describing: body), privacy: .public)")
        }
    }
}
