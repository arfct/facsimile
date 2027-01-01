import Foundation
import UIKit
import WebKit

/// Draws a transmission with the renderer page bundled from `server/public/`
/// (plan, "The renderer"), in a web view kept in a window out of sight,
/// and returns the sheet as a thresholded 1-bit bitmap, one pixel per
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
        case blank

        var errorDescription: String? {
            switch self {
            case .noPage: "renderer page missing from the app bundle"
            case .noWindow: "no window to render in"
            case .load(let s): "renderer page did not load: \(s)"
            case .script(let s): "render() failed: \(s)"
            case .badSize: "render() returned no usable size"
            case .snapshot(let s): "snapshot failed: \(s)"
            case .encode: "PNG encoding failed"
            case .blank: "the sheet was drawn with no ink"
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
    private let clip: UIView = {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()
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

        let bitmap = try await capture(webView, width: width, height: height)
        guard let png = Threshold.png(bitmap) else { throw Failure.encode }
        // Every sheet prints at least its header, so one with no ink is a
        // capture that failed. Throwing keeps it from being saved and
        // confirmed: the server offers the fax again.
        guard bitmap.hasInk else { throw Failure.blank }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        Log.render.info("Rendered \(width)x\(height) in \(ms) ms")
        return Result(bitmap: bitmap, png: png, fields: fields)
    }

    /// The sheet as dots, captured `bandHeight` dots at a time. A capture that
    /// is too tall comes out with parts missing or all white, with no error:
    /// 576 dots wide, 3,000 dots was whole and 3,500 was not (simulator).
    private func capture(_ webView: WKWebView, width: Int, height: Int) async throws -> Threshold.Bitmap {
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height)
        for top in stride(from: 0, to: height, by: Self.bandHeight) {
            let rows = min(Self.bandHeight, height - top)
            let cg = try await captureBand(webView, top: top, width: width, height: rows)
            guard let band = Threshold.bitmap(from: cg, width: width, height: rows) else { throw Failure.encode }
            pixels += band.pixels
        }
        return Threshold.Bitmap(width: width, height: height, pixels: pixels)
    }

    private static let bandHeight = 1024

    /// `height` dots of the sheet from `top` as an image, `captureScale`
    /// pixels per CSS pixel.
    ///
    /// Taken as a PDF, not with `takeSnapshot`: a snapshot needs the screen to
    /// update, so with the app in the background it waits until the app is in
    /// front again, and gives an all-white image with no error when iOS ends
    /// the web content process first. The PDF is drawn without the screen.
    ///
    /// Captured larger than one pixel per dot because a direct draw at that
    /// size greys out strokes thinner than a pixel, which the cut at 128 then
    /// drops ("RLAD AND KLEP"). Threshold.bitmap averages each block of
    /// pixels into a dot instead.
    private func captureBand(_ webView: WKWebView, top: Int, width: Int, height: Int) async throws -> CGImage {
        let size = CGSize(width: width, height: height)
        let config = WKPDFConfiguration()
        config.rect = CGRect(origin: CGPoint(x: 0, y: top), size: size)
        let data: Data
        do {
            data = try await webView.pdf(configuration: config)
        } catch {
            throw Failure.snapshot(Self.describe(error))
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1)
        else { throw Failure.snapshot("no PDF page") }
        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.captureScale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // A PDF page's origin is the bottom left.
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.scaleBy(x: 1, y: -1)
            context.cgContext.drawPDFPage(page)
        }
        guard let cg = image.cgImage else { throw Failure.snapshot("no CGImage") }
        return cg
    }

    private static let captureScale: CGFloat = 3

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
        // In a window, so WebKit lays out and paints it, but clipped out of
        // sight: Messages shows an extension's window around its view.
        holder.insertSubview(clip, at: 0)
        clip.addSubview(view)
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
