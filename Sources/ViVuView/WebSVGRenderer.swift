import AppKit
import os
import ViVuCore
import WebKit

/// Draws the SVG files that AppKit's own SVG support (CoreSVG) gets wrong with WebKit, the engine Safari and Quick
/// Look's preview use (docs/TECH_SPEC.md §4.5): CoreSVG ignores `<style>` sheets (shapes styled by class come out
/// filled black) and cannot draw HTML in `<foreignObject>` (Mermaid and draw.io labels vanish).
///
/// Called on decode threads; the web views live on the main thread, which only steers them: parsing, layout and
/// painting run in WebKit's own processes, so the main thread is not held while a picture is drawn. Two pages: one
/// keeps the image on screen open (zooming draws its on-screen part again and again; a big diagram takes a second
/// or more to load), the other draws the rest (neighbours, thumbnails). Each draws one picture at a time and is
/// dropped after a while unused. The pages run no script of their own, load nothing from the network, and keep no
/// data on disk.
@MainActor
final class WebSVGRenderer {
    /// Files CoreSVG cannot draw (CSS sheets, HTML labels) or draws far too slowly (checked on the decode thread
    /// before choosing a renderer): a 6 MB Graphviz diagram with 50,000 `<use>` glyphs took 60 s in CoreSVG, 4 s
    /// in WebKit.
    nonisolated static func needsWebKit(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        if data.count > VectorImage.largeFileBytes { return true }
        return ["<style", "<svg:style", "foreignObject", "<?xml-stylesheet"].contains { data.range(of: Data($0.utf8)) != nil }
    }

    /// The document's size in CSS pixels, for SVGs that declare none (`width="100%"`, no viewBox): what it draws.
    nonisolated static func size(_ url: URL) throws -> CGSize {
        let version = fileVersion(url)
        return try wait { try await shared.page(for: url).measure(url, version: version) }
    }

    /// `region` of the document (unit rect, origin top-left) drawn into `size` pixels.
    nonisolated static func draw(_ url: URL, region: CGRect, _ size: PixelSize) throws -> PixelBuffer {
        let version = fileVersion(url)
        let shot = try wait {
            try await shared.page(for: url).snapshot(url, version: version, region: region, size: size, urgent: url == shared.shownURL)
        }
        return try place(shot, size)
    }

    /// Copies the region's pixels out of the snapshot, 1:1: the snapshot covers whole page pixels around the region
    /// at the scale asked for, so the region is cut out at whole snapshot pixels (at most half a pixel off; scaling
    /// it into place instead would blur every line). Drawn straight from the snapshot in bands on several threads:
    /// turning the snapshot into a CGImage first converts all of it on the main thread (WebKit often hands over
    /// 16-bit float pixels), 0.3 s for a 5K screen's worth; the bands take 0.04–0.06 s.
    nonisolated static func place(_ shot: Shot, _ size: PixelSize) throws -> PixelBuffer {
        let image = shot.image
        guard let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0, image.size.width > 0 else {
            throw DecodeError.unsupported
        }
        let wide = Double(rep.pixelsWide), high = Double(rep.pixelsHigh)
        let perPoint = wide / image.size.width
        let pixels = PixelBuffer(width: size.width, height: size.height)
        // Snapshot px per page px as it came out; WebKit picks the device scale itself (a web view outside a window
        // takes it from a screen), which may not be the one asked for.
        let actual = wide / shot.covers.width
        if abs(actual / shot.scale - 1) > 0.002 {
            guard let context = pixels.makeContext() else { throw DecodeError.unsupported }
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            graphics.imageInterpolation = .high
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            let from = NSRect(x: (shot.region.minX - shot.covers.minX) * actual / perPoint,
                              y: (shot.covers.maxY - shot.region.maxY) * actual / perPoint,
                              width: shot.region.width * actual / perPoint, height: shot.region.height * actual / perPoint)
            let drawn = CGSize(width: shot.region.width * shot.scale, height: shot.region.height * shot.scale)
            image.draw(in: NSRect(x: 0, y: Double(size.height) - drawn.height, width: drawn.width, height: drawn.height),
                       from: from, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            return pixels
        }
        let left = ((shot.region.minX - shot.covers.minX) * actual).rounded()
        let top = ((shot.region.minY - shot.covers.minY) * high / shot.covers.height).rounded()
        // The cut, in snapshot pixels; a pixel short at an edge (rounding) stays transparent.
        let width = min(Double(size.width), wide - left), height = min(Double(size.height), high - top)
        guard width > 0, height > 0 else { throw DecodeError.unsupported }
        let bands = max(1, min(8, size.height / 256))
        let failed = OSAllocatedUnfairLock(initialState: false)
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            // Rows y0..<y1 of the bitmap, from the top; the snapshot's coordinates go up, in points.
            let y0 = size.height * band / bands, y1 = min(size.height * (band + 1) / bands, Int(height))
            guard y1 > y0, let context = CGContext(data: pixels.data + y0 * pixels.bytesPerRow, width: size.width, height: y1 - y0,
                                                   bitsPerComponent: 8, bytesPerRow: pixels.bytesPerRow,
                                                   space: PixelBuffer.colorSpace, bitmapInfo: PixelBuffer.bitmapInfo) else {
                if y1 > y0 { failed.withLock { $0 = true } }
                return
            }
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            graphics.imageInterpolation = .none
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            let from = NSRect(x: left / perPoint, y: (high - top - Double(y1)) / perPoint,
                              width: width / perPoint, height: Double(y1 - y0) / perPoint)
            image.draw(in: NSRect(x: 0, y: 0, width: width, height: Double(y1 - y0)), from: from, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        if failed.withLock({ $0 }) { throw DecodeError.unsupported }
        return pixels
    }

    /// A snapshot: `image` shows the page rect `covers` (whole page pixels) around `region` (the rect asked for), both
    /// in page CSS pixels.
    struct Shot: Sendable {
        let image: NSImage
        let covers: CGRect
        let region: CGRect
        /// Output px per page px asked for.
        let scale: Double
    }

    /// The document's laid-out page changed since the tile grid was made from it (the file changed on disk).
    struct PageChanged: Error {}

    // MARK: Tiles (docs/TECH_SPEC.md §4.5)

    /// The page the document is laid out on (CSS px): the space vector tiles are cut from. Loads and lays out the
    /// document if needed (at once when the first drawing already did). `version`: the file's modification date as
    /// the meta read it (no `stat` here, on the main thread).
    static func pageSize(_ url: URL, version: Date?) async throws -> CGSize {
        try await shared.page(for: url).pageSize(url, version: version)
    }

    /// One tile: `pageRect` (page px) drawn into `size` pixels, on the page of the image on screen. Called on the main
    /// actor; no decode thread waits for it. `stillWanted` runs when the tile's turn comes (tiles queue behind the
    /// page's other pictures): one no longer wanted is skipped without drawing (`DecodeError.cancelled`).
    /// `scale`: output px per page px (the tile's level), the same for every tile of a level, so neighbours line up
    /// even where the last pixel column of an edge tile holds less than a full pixel.
    static func tile(_ url: URL, version: Date?, pageRect: CGRect, scale: Double, expectedPage: CGSize,
                     stillWanted: @escaping @MainActor () -> Bool) async throws -> Shot {
        try await shared.page(for: url).tile(url, version: version, pageRect: pageRect, scale: scale,
                                             expectedPage: expectedPage, stillWanted: stillWanted)
    }

    /// The image on screen (any kind, or none): its SVG gets a page of its own. Its document is often open already
    /// in the other page (drawn ahead as a neighbour): that page becomes the shown one. Otherwise the pages swap
    /// roles: the image shown before stays open in the other page (going back is common), and what the other page
    /// held is replaced at the next picture (a picture being drawn there is finished first, not cut short).
    static func show(_ url: URL?) {
        let renderer = shared
        guard url != renderer.shownURL else { return }
        renderer.shownURL = url
        guard let url, VectorImage.isVector(url) else {
            // No SVG on screen: both pages go after a while unused (the one shown before stays for going back).
            renderer.shown.armIdleRelease()
            renderer.other.armIdleRelease()
            return
        }
        if !renderer.shown.holds(url) { swap(&renderer.shown, &renderer.other) }
        renderer.shown.cancelIdleRelease()
        renderer.other.armIdleRelease()
    }

    /// Read on the decode thread (no `stat` on the main one): a file changed on disk is loaded again.
    private nonisolated static func fileVersion(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Starts WebKit's processes ahead of the first SVG (a folder with SVGs was opened): its first picture is then
    /// ~0.2 s sooner. The web views go again when unused for a while, like after drawing.
    static func prewarm() {
        Task { @MainActor in
            for page in [shared.shown, shared.other] { await page.prewarm() }
            // Timers decided after the awaits (the pages may have swapped): the page of an SVG on screen keeps it.
            shared.other.armIdleRelease()
            if shared.shownURL.map(VectorImage.isVector) != true { shared.shown.armIdleRelease() }
        }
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

    // MARK: Pages

    private static let shared = WebSVGRenderer()
    private var shownURL: URL?
    private var shown = WebSVGPage()
    private var other = WebSVGPage()

    private func page(for url: URL) -> WebSVGPage {
        if url == shownURL { return shown }
        other.armIdleRelease()
        return other
    }
}

/// One web view drawing one document at a time, kept open between pictures.
@MainActor
private final class WebSVGPage: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var loading: CheckedContinuation<Void, Error>?
    /// The load `loading` waits for: others (the blank page that warms WebKit up) are not its end.
    private var navigation: WKNavigation?
    /// The job drawing now; the next one waits for it (one page, one document at a time).
    private var tail: Task<Void, Never>?
    private var idleRelease: Timer?
    /// The document open, with the file's modification date when it was loaded and the page size it was laid out
    /// at (CSS pixels; nil until the first picture).
    private var loaded: (url: URL, version: Date?, page: CGSize?)?
    /// The document being opened.
    private var opening: URL?
    /// Snapshot px per point of the web view, from its last snapshot.
    private var deviceScale: Double?

    func holds(_ url: URL) -> Bool { loaded?.url == url || opening == url }

    typealias Shot = WebSVGRenderer.Shot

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

    /// Run on the document before the app changes anything in it (once per load): its size in CSS pixels and the
    /// viewBox drawing places in the picture. Absolute width/height: the size WebKit gives the root; otherwise what
    /// the content covers. Without a viewBox the drawing is placed by its own coordinates: one around what it covers
    /// (or its declared box).
    private static let prepare = """
        const s = document.documentElement; if (!s || s.localName !== 'svg') return null;
        if (!s.dataset.vivuBox) {
          const absolute = v => v && !/%|em|ex|vw|vh/.test(v);
          const r = s.getBoundingClientRect();
          const fixed = absolute(s.getAttribute('width')) && absolute(s.getAttribute('height')) && r.width > 0 && r.height > 0;
          // getBBox walks every element (0.6 s for a 50,000-element diagram): only when nothing is declared.
          const v = s.viewBox.baseVal, hasBox = s.getAttribute('viewBox') && v && v.width > 0 && v.height > 0;
          // With a viewBox, its shape (scaled to one absolute width or height, if any), like the size the viewer reads
          // from the root element: the tiles map the page onto that size.
          const b = fixed || hasBox ? null : s.getBBox();
          const wa = absolute(s.getAttribute('width')) && r.width > 0, ha = absolute(s.getAttribute('height')) && r.height > 0;
          const size = fixed ? [r.width, r.height]
            : hasBox ? (wa ? [r.width, r.width * v.height / v.width] : ha ? [r.height * v.width / v.height, r.height] : [v.width, v.height])
            : [b.width, b.height];
          const box = hasBox ? [v.x, v.y, v.width, v.height] : fixed ? [0, 0, r.width, r.height] : [b.x, b.y, b.width, b.height];
          s.dataset.vivuSize = size.join(' '); s.dataset.vivuBox = box.join(' ');
        }
        """

    func measure(_ url: URL, version: Date?) async throws -> CGSize {
        try await serial {
            let web = try await self.load(url, version: version)
            let script = "(() => { \(Self.prepare) return s.dataset.vivuSize.split(' ').map(Number); })()"
            guard let box = try await web.evaluateJavaScript(script) as? [Double], box.count == 2, box[0] > 0, box[1] > 0 else {
                throw DecodeError.unsupported
            }
            return CGSize(width: box[0], height: box[1])
        }
    }

    func snapshot(_ url: URL, version: Date?, region: CGRect, size: PixelSize, urgent: Bool) async throws -> Shot {
        try await serial {
            let web = try await self.load(url, version: version)
            let page = try await self.layOut(web)
            let exact = CGRect(x: region.minX * page.width, y: region.minY * page.height,
                               width: region.width * page.width, height: region.height * page.height)
            return try await self.snap(web, page: page, exact: exact, scale: Double(size.width) / exact.width, urgent: urgent)
        }
    }

    func pageSize(_ url: URL, version: Date?) async throws -> CGSize {
        try await serial { try await self.layOut(try await self.load(url, version: version)) }
    }

    func tile(_ url: URL, version: Date?, pageRect: CGRect, scale: Double, expectedPage: CGSize,
              stillWanted: @escaping @MainActor () -> Bool) async throws -> Shot {
        try await serial {
            guard stillWanted() else { throw DecodeError.cancelled }
            let web = try await self.load(url, version: version)
            let page = try await self.layOut(web)
            guard page == expectedPage else { throw WebSVGRenderer.PageChanged() }
            // The page was laid out (and drawn) before the first tile: no need to wait for a screen update, which a
            // web view outside any window gets late.
            return try await self.snap(web, page: page, exact: pageRect, scale: scale, urgent: true, afterScreenUpdates: false)
        }
    }

    /// Snapshot of the page px around `exact`, scaled so that `exact` spans `size` pixels. Painting a part of a
    /// laid-out page skips what lies outside it; laying the page out again for each picture cost 0.2–0.4 s for a
    /// 50,000-element diagram. Snapshots take whole page pixels: the ones covering `exact` (edges within a millionth
    /// of a pixel count as on it: tile edges are exact binary fractions), and `place` cuts `exact` out.
    /// `urgent`: for the image on screen, painted at full priority; neighbours and thumbnails stay in the background.
    private func snap(_ web: WKWebView, page: CGSize, exact: CGRect, scale: Double, urgent: Bool,
                      afterScreenUpdates: Bool = true) async throws -> Shot {
        let x0 = (exact.minX + 1e-6).rounded(.down), y0 = (exact.minY + 1e-6).rounded(.down)
        let x1 = (exact.maxX - 1e-6).rounded(.up), y1 = (exact.maxY - 1e-6).rounded(.up)
        let covers = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(CGRect(origin: .zero, size: page))
        guard exact.width > 0, !covers.isEmpty else { throw DecodeError.unsupported }
        // snapshotWidth is in points: device px over the web view's device scale, as the last snapshot showed it.
        let device = deviceScale ?? NSScreen.main?.backingScaleFactor ?? 2
        let configuration = WKSnapshotConfiguration()
        configuration.rect = covers
        configuration.snapshotWidth = NSNumber(value: covers.width * scale / device)
        configuration.afterScreenUpdates = afterScreenUpdates
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            // A web view outside any window has its WebKit process at background priority a few seconds after the
            // last load (a 1536 px tile took 45–60 ms instead of 7–8 ms). A script of the app lifts that while it
            // runs, so the picture of the image on screen gets a no-op script just before and just after it: the
            // process handles messages in order, the snapshot is painted between the two (docs/TECH_SPEC.md §4.5).
            if urgent { web.evaluateJavaScript("0", completionHandler: nil) }
            web.takeSnapshot(with: configuration) { image, error in
                if let image { continuation.resume(returning: image) } else { continuation.resume(throwing: error ?? DecodeError.unsupported) }
            }
            if urgent { web.evaluateJavaScript("0", completionHandler: nil) }
        }
        if let rep = image.representations.first, image.size.width > 0, rep.pixelsWide > 0 {
            deviceScale = Double(rep.pixelsWide) / image.size.width
        }
        return Shot(image: image, covers: covers, region: exact, scale: scale)
    }

    /// Lays the open document out once, at its own size within `Tuning.svgLayoutSide`: the whole viewBox, the web
    /// view as big as the page (snapshots only see what lies inside the view). The web view paints no background
    /// of its own: transparent stays transparent, a background the file sets is kept.
    private func layOut(_ web: WKWebView) async throws -> CGSize {
        if let page = loaded?.page { return page }
        let script = """
        (() => { \(Self.prepare)
          const [w, h] = s.dataset.vivuSize.split(' ').map(Number);
          const k = Math.min(Math.max(Math.max(w, h), \(Tuning.svgLayoutSide.lowerBound)), \(Tuning.svgLayoutSide.upperBound)) / Math.max(w, h);
          s.setAttribute('viewBox', s.dataset.vivuBox);
          s.setAttribute('width', w * k); s.setAttribute('height', h * k);
          s.style.maxWidth = 'none'; s.style.maxHeight = 'none';
          return [w * k, h * k]; })()
        """
        guard let size = try await web.evaluateJavaScript(script) as? [Double], size.count == 2, size[0] > 0, size[1] > 0 else {
            throw DecodeError.unsupported
        }
        let page = CGSize(width: size[0], height: size[1])
        web.frame = CGRect(origin: .zero, size: page)
        loaded?.page = page
        return page
    }

    /// Opens `url` in the web view and waits until it has loaded; the document already open is kept.
    private func load(_ url: URL, version: Date?) async throws -> WKWebView {
        let web = try await makeWebView()
        if let loaded, loaded.url == url, loaded.version == version { return web }
        loaded = nil
        opening = url
        defer { if opening == url { opening = nil } }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loading?.resume(throwing: DecodeError.cancelled)
            loading = continuation
            navigation = web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        loaded = (url, version, nil)
        return web
    }

    func prewarm() async {
        guard webView == nil, let web = try? await makeWebView() else { return }
        // A picture may have started meanwhile in the same web view: a blank page now would cut its load short.
        guard loaded == nil, opening == nil, navigation == nil else { return }
        web.loadHTMLString("", baseURL: nil)
    }

    private func makeWebView() async throws -> WKWebView {
        if let webView { return webView }
        let rules = try await Self.blockNetwork()
        // Another caller (warming up, a picture) may have made it while the rules compiled: a second web view
        // would replace the one holding the document, and pictures of it would come out blank.
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        // Nothing kept on disk (no cache, no cookies), no script from the file itself (the app's own measuring
        // script still runs), nothing fetched from the network: a picture must not call home when it is viewed.
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.add(rules)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        webView = web
        return web
    }

    private static var rules: WKContentRuleList?

    private static func blockNetwork() async throws -> WKContentRuleList {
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
        if let rules { return rules }
        rules = compiled
        return compiled
    }

    /// The page of the image on screen stays open while it is shown; the other goes after a while unused.
    func armIdleRelease() {
        idleRelease?.invalidate()
        idleRelease = Timer.scheduledTimer(withTimeInterval: Tuning.svgWebKitIdleRelease, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
    }

    func cancelIdleRelease() {
        idleRelease?.invalidate()
        idleRelease = nil
    }

    private func release() {
        cancelIdleRelease()
        loading?.resume(throwing: DecodeError.cancelled)
        loading = nil
        navigation = nil
        loaded = nil
        opening = nil
        webView?.navigationDelegate = nil
        webView = nil
    }

    private func finish(_ navigation: WKNavigation?, _ error: Error?) {
        guard let navigation, navigation === self.navigation else { return }
        if let error { loading?.resume(throwing: error) } else { loading?.resume() }
        loading = nil
        self.navigation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(navigation, nil) }

    /// WebKit's process died (out of memory on a huge page): start again with a fresh one at the next picture; the
    /// load waiting for it ends instead of hanging the page.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        release()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(navigation, error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(navigation, error)
    }
}
