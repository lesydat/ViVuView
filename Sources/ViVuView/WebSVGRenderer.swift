import AppKit
import os
import ViVuCore
import WebKit

/// Draws the SVG files that AppKit's own SVG support (CoreSVG) gets wrong with WebKit, the engine Safari and Quick
/// Look's preview use (docs/TECH_SPEC.md §4.5): CoreSVG ignores `<style>` sheets (shapes styled by class come out
/// filled black) and cannot draw HTML in `<foreignObject>` (Mermaid and draw.io labels vanish).
///
/// Called on decode threads; the web view lives on the main thread, which only steers it: parsing, layout and
/// painting run in WebKit's own process, so the main thread is not held while a picture is drawn. Pictures are
/// drawn one at a time in one reused web view, dropped after a while unused. The page runs no script of its own,
/// loads nothing from the network, and keeps no data on disk.
@MainActor
final class WebSVGRenderer: NSObject, WKNavigationDelegate {
    /// What the file uses that CoreSVG cannot draw (checked on the decode thread before choosing a renderer).
    nonisolated static func needsWebKit(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return ["<style", "<svg:style", "foreignObject", "<?xml-stylesheet"].contains { data.range(of: Data($0.utf8)) != nil }
    }

    /// The document's size in CSS pixels, for SVGs that declare none (`width="100%"`, no viewBox): what it draws.
    nonisolated static func size(_ url: URL) throws -> CGSize {
        let box = try wait { try await shared.measure(url) }
        return CGSize(width: box.width, height: box.height)
    }

    /// The whole document drawn into `size` pixels.
    nonisolated static func draw(_ url: URL, _ size: PixelSize) throws -> PixelBuffer {
        let image = try wait { try await shared.snapshot(url, size: size) }
        let pixels = PixelBuffer(width: size.width, height: size.height)
        guard let context = pixels.makeContext() else { throw DecodeError.unsupported }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return pixels
    }

    // MARK: Waiting on the main thread from a decode thread

    private nonisolated static func wait<T: Sendable>(_ work: @escaping @MainActor @Sendable () async throws -> T) throws -> T {
        // The main thread would wait for itself: callers there (none today) get CoreSVG instead.
        guard !Thread.isMainThread else { throw DecodeError.unsupported }
        let result = OSAllocatedUnfairLock<Result<T, Error>?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in
            let outcome: Result<T, Error>
            do { outcome = .success(try await work()) } catch { outcome = .failure(error) }
            result.withLock { $0 = outcome }
            done.signal()
        }
        guard done.wait(timeout: .now() + Tuning.svgWebKitTimeout) == .success, let outcome = result.withLock({ $0 }) else {
            throw DecodeError.unsupported
        }
        return try outcome.get()
    }

    // MARK: The web view

    private static let shared = WebSVGRenderer()
    private var webView: WKWebView?
    private var rules: WKContentRuleList?
    private var loading: CheckedContinuation<Void, Error>?
    /// The job drawing now; the next one waits for it (one web view, one page at a time).
    private var tail: Task<Void, Never>?
    private var idleRelease: Timer?

    /// Runs `body` after the jobs queued before it.
    private func serial<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let job = Task { @MainActor in
            await previous?.value
            return try await body()
        }
        tail = Task { _ = try? await job.value }
        return try await job.value
    }

    private func measure(_ url: URL) async throws -> CGSize {
        try await serial {
            let web = try await self.load(url)
            // Absolute width/height: the size WebKit gives the root; otherwise what the content covers.
            let script = """
            (() => { const s = document.documentElement; if (!s || s.localName !== 'svg') return null;
              const absolute = v => v && !/%|em|ex|vw|vh/.test(v);
              const r = s.getBoundingClientRect();
              if (absolute(s.getAttribute('width')) && absolute(s.getAttribute('height')) && r.width > 0 && r.height > 0) return [r.width, r.height];
              const b = s.getBBox(); return [b.width, b.height]; })()
            """
            guard let box = try await web.evaluateJavaScript(script) as? [Double], box.count == 2, box[0] > 0, box[1] > 0 else {
                throw DecodeError.unsupported
            }
            return CGSize(width: box[0], height: box[1])
        }
    }

    private func snapshot(_ url: URL, size: PixelSize) async throws -> CGImage {
        try await serial {
            let web = try await self.load(url)
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let points = CGSize(width: Double(size.width) / scale, height: Double(size.height) / scale)
            // Without a viewBox the drawing is placed by its own coordinates: give it one around what it covers
            // (or its declared box), then lay the root out at exactly the size asked for. The web view paints no
            // background of its own: transparent stays transparent, a background the file sets is kept.
            let script = """
            (() => { const s = document.documentElement; if (!s || s.localName !== 'svg') return false;
              if (!s.getAttribute('viewBox')) {
                const absolute = v => v && !/%|em|ex|vw|vh/.test(v);
                const r = s.getBoundingClientRect();
                if (absolute(s.getAttribute('width')) && absolute(s.getAttribute('height')) && r.width > 0 && r.height > 0) {
                  s.setAttribute('viewBox', `0 0 ${r.width} ${r.height}`);
                } else { const b = s.getBBox(); s.setAttribute('viewBox', `${b.x} ${b.y} ${b.width} ${b.height}`); }
              }
              s.setAttribute('width', '\(points.width)'); s.setAttribute('height', '\(points.height)');
              s.style.maxWidth = 'none'; s.style.maxHeight = 'none';
              return true; })()
            """
            guard try await web.evaluateJavaScript(script) as? Bool == true else { throw DecodeError.unsupported }
            web.frame = CGRect(origin: .zero, size: points)
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(origin: .zero, size: points)
            configuration.snapshotWidth = NSNumber(value: Double(points.width))
            configuration.afterScreenUpdates = true
            let image = try await web.takeSnapshot(configuration: configuration)
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw DecodeError.unsupported }
            return cgImage
        }
    }

    /// Opens `url` in the web view and waits until it has loaded.
    private func load(_ url: URL) async throws -> WKWebView {
        idleRelease?.invalidate()
        idleRelease = Timer.scheduledTimer(withTimeInterval: Tuning.svgWebKitIdleRelease, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
        let web = try await makeWebView()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loading?.resume(throwing: DecodeError.cancelled)
            loading = continuation
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return web
    }

    private func makeWebView() async throws -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        // Nothing kept on disk (no cache, no cookies), no script from the file itself (the app's own measuring
        // script still runs), nothing fetched from the network: a picture must not call home when it is viewed.
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.add(try await blockNetwork())
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        webView = web
        return web
    }

    private func blockNetwork() async throws -> WKContentRuleList {
        if let rules { return rules }
        // Content rules take no alternatives ("a|b"): one rule per scheme.
        let rule = "[" + ["^https?://", "^wss?://", "^ftp://"].map {
            #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"#
        }.joined(separator: ",") + "]"
        // The compiled rule (a few bytes, no image data) has to live in a folder: the temporary one.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ViVuView-SVGRules", isDirectory: true)
        guard let store = WKContentRuleListStore(url: folder),
              let compiled = try await store.compileContentRuleList(forIdentifier: "block-network", encodedContentRuleList: rule) else {
            throw DecodeError.unsupported
        }
        rules = compiled
        return compiled
    }

    private func release() {
        loading?.resume(throwing: DecodeError.cancelled)
        loading = nil
        webView?.navigationDelegate = nil
        webView = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading?.resume()
        loading = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading?.resume(throwing: error)
        loading = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading?.resume(throwing: error)
        loading = nil
    }
}
