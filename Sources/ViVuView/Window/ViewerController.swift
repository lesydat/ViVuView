import AppKit
import Metal
import ViVuCore
import ViVuRender

/// A decoded texture together with the image facts it belongs to. Metal textures are thread-safe,
/// so passing one between threads is fine.
struct DecodedTexture: @unchecked Sendable {
    let texture: MTLTexture
    let meta: ImageMeta
    /// Texture width relative to the oriented image width (1 = full resolution).
    let coverage: Double
}

/// Owns the main window and everything shown in it (docs/TECH_SPEC.md §5.4, docs/UI_SPEC.md §2).
/// Input and chrome live in ViewerController+Input.swift.
@MainActor
final class ViewerController: NSObject, NSWindowDelegate {
    let renderer: Renderer
    let scheduler = DecodeScheduler()
    let settings = Settings.shared
    let window: ViewerWindow
    let content: ViewerContentView
    let metalView: MetalView
    let messageView: MessageView
    let titleBar: TitleBarOverlay
    let statusBar: StatusBar
    let zoomBadge: ZoomBadge
    /// The zoom the status bar last showed: the badge shows it again whenever it changes (`noteZoomShown`).
    var shownZoom: String?
    /// A new image or a quiet zoom is being set up: its zoom is recorded without the badge.
    var quietZoom = false
    /// Scripts set the panel ratio themselves (`action panel-ratio:`), so their zoom steps do not depend on the screen.
    var panelRatioOverride: Double?
    /// In the middle of the picture while the user waits for pixels (docs/UI_SPEC.md §11).
    let loadingSpinner: LoadingSpinner

    // Current image
    var currentURL: URL? {
        // An SVG drawn by WebKit keeps its document open while it is on screen (zooming redraws parts of it).
        didSet { if currentURL != oldValue { WebSVGRenderer.show(currentURL) } }
    }
    var meta: ImageMeta?
    var texture: DecodedTexture?
    var viewport = Viewport(scale: 1, center: .zero, isFit: true)
    var infoTicket: DecodeTicket?
    var info: ImageInfo?
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    var isLoading = false
    /// The window waits for the first picture before it shows (`showWhenLoaded`).
    private var revealPending = false
    var lastError: String?
    /// Folder, position and decoded neighbours (ViewerController+Navigation.swift).
    let nav = NavigationState()
    /// Transition, bounce and gesture animation state (ViewerController+Transition.swift).
    let fx = EffectsState()
    /// Thumbnails (RAM only) for stage 0, the filmstrip and the gallery.
    let thumbs: ThumbnailService
    let strip = FilmstripState()
    let gallery = GalleryState()
    let detail = DetailState(budgetMB: Settings.shared.tileMemoryMB)
    let infoPanelState = InfoState()
    let animation = AnimationState()
    private var memoryWatcher: MemoryPressureWatcher?
    var memoryLevel: MemoryPressureWatcher.Level { memoryWatcher?.level ?? .normal }

    // Window behaviour
    /// The user resized the window by hand: later images fit inside that frame (docs/UI_SPEC.md §2.1).
    var fixedFrame = false
    /// Set by `open(_:)`: the next window resize centers the window on the screen.
    var centerOnNextResize = true
    /// Sort order the folder was last scanned with.
    var appliedSort = "\(Settings.shared.sortFollowsFinder)/\(Settings.shared.sortKey.rawValue)/\(Settings.shared.sortAscending)"
    private var lastFitKey: TimeInterval = 0
    private var resizingProgrammatically = false
    /// Entering or leaving full screen: the system's own resize must not count as the user fixing the frame.
    private var fullScreenTransition = false {
        // After the notification that ended it has run (a toggle inside `windowDidEnterFullScreen` is not safe).
        didSet { if !fullScreenTransition && pendingEscape { Task { @MainActor [weak self] in self?.runPendingEscape() } } }
    }
    /// Esc pressed while the window was entering or leaving full screen, or the gallery was animating: it runs
    /// when that ends instead of being lost (a toggle during the system's animation does nothing).
    var pendingEscape = false
    private var fullScreenRequest = 0
    /// The system began the requested transition (`windowWill…FullScreen`); reset when it ends.
    private var fullScreenStarted = false

    // Chrome and mouse state (used by ViewerController+Input.swift)
    var chromeVisible = false
    var chromeHideTask: Task<Void, Never>?
    var statusPinned = false
    var mouseDownEvent: NSEvent?
    var dragged = false
    var clickActivatesWindow = false
    /// Screen position of the last pointer event that showed the chrome.
    var lastPointer: CGPoint?
    /// Scripts drive hover themselves (ScriptRunner).
    var ignoresRealPointer = false
    var pendingClick: Task<Void, Never>?
    /// Present while the translucent background is chosen (`applyBackground`).
    var backdrop: Backdrop?

    init(renderer: Renderer) {
        self.renderer = renderer
        window = ViewerWindow()
        metalView = MetalView(renderer: renderer)
        messageView = MessageView(frame: .zero)
        content = ViewerContentView(frame: NSRect(origin: .zero, size: ViewerWindow.emptySize))
        titleBar = TitleBarOverlay(frame: NSRect(x: 0, y: 0, width: ViewerWindow.emptySize.width, height: TitleBarOverlay.minimumHeight))
        statusBar = StatusBar(frame: NSRect(x: 0, y: 0, width: ViewerWindow.emptySize.width, height: StatusBar.height))
        zoomBadge = ZoomBadge(frame: NSRect(x: 0, y: 0, width: 72, height: 26))
        loadingSpinner = LoadingSpinner(frame: NSRect(x: 0, y: 0, width: LoadingSpinner.side, height: LoadingSpinner.side))
        thumbs = ThumbnailService(renderer: renderer, scheduler: scheduler, budgetMB: Settings.shared.effectiveThumbnailMemoryMB)
        super.init()
        thumbs.onThumbnail.append { [weak self] url in
            self?.thumbnailArrivedForNavigation(url)
            if self?.galleryOpen == true { self?.metalView.setNeedsRender() }
        }
        thumbs.onSizes.append { [weak self] in
            guard let self, galleryOpen else { return }
            rebuildGalleryLayout(keepAnchor: gallery.hovered ?? gallery.selected)
        }
        content.controller = self
        content.addFill(metalView)
        content.addFill(messageView)
        content.addSubview(loadingSpinner)
        content.addSubview(titleBar)
        content.addSubview(statusBar)
        content.addSubview(zoomBadge)
        layoutOverlays()
        window.contentView = content
        window.initialFirstResponder = content
        window.delegate = self
        titleBar.onCommand = { [weak self] in self?.perform($0) }
        for view in [titleBar, statusBar] as [NSView] { view.alphaValue = 0; view.isHidden = true }
        messageView.message = String(localized: "viewer.emptyHint", defaultValue: "Drop an image here, double-click or press ⌘O to open")
        // Every frame may change what is sharp on screen (a tile arrived, the view moved): the spinner follows.
        metalView.sceneProvider = { [weak self] size in
            guard let self else { return [] }
            let quads = scene(viewSize: size)
            updateLoadingSpinner()
            return quads
        }
        observeSettings()
        observeGalleryColumns()
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.unitMayHaveChanged() }
        }
        observeBackdrop()
        // The stored background from the first frame (before, only a later settings change applied it).
        applyBackground()
        updateTitleBarVisibility()
        memoryWatcher = MemoryPressureWatcher { [weak self] level in self?.memoryPressureChanged(level) }
    }

    func show() {
        revealPending = false
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(content)
        layoutInfoPanel()
        // The first frame goes out with the window (hidden until now, its layer may hold nothing yet).
        metalView.renderNow(synchronously: true)
    }

    /// Launched to open a file: the window shows with the first picture (or error) instead of empty, unless that
    /// takes longer than `Tuning.launchRevealTimeout` (docs/UI_SPEC.md §11). The file may arrive after this call
    /// (Finder sends it after launch finished); `finishLoad` shows the window.
    func showWhenLoaded() {
        revealPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Tuning.launchRevealTimeout))
            guard let self, revealPending else { return }
            show()
        }
    }

    // MARK: Opening

    /// Long side of the largest screen in device pixels: the size stage 1 decodes to.
    var screenLongSide: Int {
        let sides = NSScreen.screens.map { Int(max($0.frame.width, $0.frame.height) * $0.backingScaleFactor) }
        return sides.max() ?? 3024
    }

    /// Shows a decoded image as the current one (called by navigation when the current slot has pixels).
    func showDecoded(_ decoded: DecodedTexture, url: URL, isNewImage: Bool) {
        texture = decoded
        meta = decoded.meta
        lastError = nil
        messageView.message = ""
        guard isNewImage else {
            // A sharper stage of the same image: keep the viewport, just redraw.
            metalView.setNeedsRender()
            animationImageShown()
            return
        }
        defer { animationImageShown() }
        // Another image, so another zoom: that is not news the badge should bring (its window resizes too).
        quietZoom = true
        defer { quietZoom = false }
        let keep = settings.keepZoom && !viewport.isFit
        if !keep { viewport = fitted(decoded.meta.orientedSize, view: viewSize, turns: 0) }
        if settings.openSize == .always100 {
            viewport = Viewport(scale: unitScale, center: CGPoint(x: Double(decoded.meta.orientedSize.width) / 2,
                                                                  y: Double(decoded.meta.orientedSize.height) / 2))
            resizeWindowToImage(zoom: 1)
        } else if settings.openSize == .alwaysFit && !fixedFrame && !isFullScreen {
            fillScreenForFit()
        } else {
            resizeWindowToImage(zoom: keep ? viewport.scale / unitScale : nil)
        }
        metalView.setNeedsRender()
        updateStatus()
        updateStatusVisibility()
    }

    /// "Luôn vừa màn hình": small images are enlarged to fill the available area.
    func fillScreenForFit() {
        guard let meta else { return }
        let image = Viewport.rotatedSize(meta.orientedSize, quarterTurns: viewport.quarterTurns)
        let f = min(availableFrame.width / image.width, availableFrame.height / image.height) / pointsPerPixel
        resizeWindowToImage(zoom: f)
        viewport = fitted(meta.orientedSize, view: viewSize, turns: viewport.quarterTurns)
    }

    func showError(_ error: String, url: URL) {
        texture = nil
        meta = nil
        lastError = error
        messageView.message = "⚠︎ \(url.lastPathComponent)\n\(error)"
        metalView.setNeedsRender()
        updateStatus()
    }

    /// Script support: waits until the current load finished (success or error).
    func waitForLoad() async {
        guard isLoading else { return }
        await withCheckedContinuation { loadWaiters.append($0) }
    }

    func finishLoad() {
        isLoading = false
        if revealPending { show() }
        let waiters = loadWaiters
        loadWaiters = []
        waiters.forEach { $0.resume() }
        updateStatus()
    }

    // MARK: Geometry

    /// Device pixels per image pixel at 100% (docs/UI_SPEC.md §3).
    var unitScale: Double { settings.renderUnit.unitScale(backingScale: metalView.backingScale, panelRatio: panelRatio) }
    /// 100% of the other render unit: a zoom stop, and the status bar names it (docs/UI_SPEC.md §6).
    var otherUnitScale: Double {
        settings.renderUnit.other.unitScale(backingScale: metalView.backingScale, panelRatio: panelRatio)
    }
    /// Panel pixels per device pixel of the window's screen (PanelPixels).
    var panelRatio: Double { panelRatioOverride ?? PanelPixels.ratio(for: window.screen ?? NSScreen.main) }
    /// Points one image pixel takes at 100%.
    var pointsPerPixel: Double { unitScale / metalView.backingScale }
    var viewSize: CGSize { metalView.drawableSize }
    var isFullScreen: Bool { window.styleMask.contains(.fullScreen) }

    var fitScale: Double {
        guard let meta else { return 1 }
        return fitted(meta.orientedSize, view: viewSize, turns: viewport.quarterTurns).scale
    }

    /// Fit viewport. Unless "Luôn vừa màn hình" is chosen, small images are not enlarged past 100%
    /// (the window may be larger than the image because of its minimum size or full screen).
    func fitted(_ image: PixelSize, view: CGSize, turns: Int) -> Viewport {
        var vp = Viewport.fit(image: image, view: view, quarterTurns: turns)
        // Vectors have no native resolution: they always fill the window.
        if settings.openSize != .alwaysFit && meta?.isVector != true { vp.scale = min(vp.scale, unitScale) }
        return vp
    }

    /// The fit `\` gives: with the window following the image, fit in the window `\` would size, not in the current
    /// one, which has followed the zoom down to its minimum size and would move the fit with every step (the zoom
    /// key stops and the floor come from this). Full screen or a frame the user set: the current window.
    var fitKeyScale: Double {
        guard let meta else { return 1 }
        guard !isFullScreen, !fixedFrame, !galleryOpen else { return fitScale }
        let image = Viewport.rotatedSize(meta.orientedSize, quarterTurns: viewport.quarterTurns)
        let size = WindowSizing.contentSize(image: image, pointsPerPixel: pointsPerPixel, available: availableFrame.size,
                                            minimum: ViewerWindow.minimumSize)
        let backing = metalView.backingScale
        let view = CGSize(width: size.width * backing, height: size.height * backing)
        return fitted(meta.orientedSize, view: view, turns: viewport.quarterTurns).scale
    }

    /// Viewport with fit resolved for the current view size.
    var effectiveViewport: Viewport {
        guard let meta, viewport.isFit else { return viewport }
        return fitted(meta.orientedSize, view: viewSize, turns: viewport.quarterTurns)
    }

    /// The picture is larger than the view, so there is something to pan (arrows pan instead of changing image).
    var isZoomed: Bool {
        guard let meta, !viewport.isFit else { return false }
        let shown = Viewport.rotatedSize(meta.orientedSize, quarterTurns: viewport.quarterTurns)
        return shown.width * viewport.scale > viewSize.width + 1 || shown.height * viewport.scale > viewSize.height + 1
    }

    /// The screen's visible area less the filmstrip, in points: a file opened lands in its middle.
    var screenFrame: CGRect {
        var frame = (window.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let strip = filmstripReservedHeight
        frame.origin.y += strip
        frame.size.height -= strip
        return frame
    }

    /// Available screen area for the window, in points.
    var availableFrame: CGRect {
        var frame = screenFrame
        // The info panel sits right of the window (docs/UI_SPEC.md §9): a window sized to the image leaves it room
        // instead of pushing it to the other side of the screen. At most a third of a narrow screen.
        if infoOpen && !isFullScreen {
            frame.size.width -= min(InfoPanelWindow.width + InfoPanelWindow.gap, frame.width / 3)
        }
        return frame
    }

    /// Sizes the window for the current image at fit, or at `zoom` (relative to 100%) when given.
    func resizeWindowToImage(zoom: Double? = nil) {
        // The gallery owns the window while it is open (a decode landing then must not shrink it to the image).
        guard let meta, !isFullScreen, !fixedFrame, !galleryOpen else { clampViewport(); return }
        let image = Viewport.rotatedSize(meta.orientedSize, quarterTurns: viewport.quarterTurns)
        let size = WindowSizing.contentSize(image: image, pointsPerPixel: pointsPerPixel, available: availableFrame.size,
                                            minimum: ViewerWindow.minimumSize, zoom: zoom)
        // A file the user opens lands in the middle of the screen; browsing keeps the window where it is. The
        // middle is the screen's, not that of the area left beside the info panel: the window alone is centered,
        // and only a window too wide for the panel's room on its right moves left (the clamp below).
        let middle = screenFrame
        let center = window.isVisible && !centerOnNextResize ? CGPoint(x: window.frame.midX, y: window.frame.midY)
                                                             : CGPoint(x: middle.midX, y: middle.midY)
        centerOnNextResize = false
        let frame = WindowSizing.frame(size: size, center: center, available: availableFrame)
        if frame != window.frame {
            resizingProgrammatically = true
            window.setFrame(frame, display: true, animate: false)
            resizingProgrammatically = false
        }
        clampViewport()
    }

    func clampViewport() {
        guard let meta else { return }
        if viewport.isFit {
            viewport = fitted(meta.orientedSize, view: viewSize, turns: viewport.quarterTurns)
        } else {
            viewport = viewport.clamped(image: meta.orientedSize, view: viewSize)
        }
    }

    // MARK: Zoom, pan, rotate

    /// Zooms to `scale` keeping `anchor` (view point, device pixels) still; grows the window with the zoom.
    func zoom(to scale: Double, anchor: CGPoint? = nil, flash: Bool = true, allowBelowFit: Bool = false) {
        guard let meta else { return }
        let wasQuiet = quietZoom
        quietZoom = wasQuiet || !flash
        defer { quietZoom = wasQuiet }
        let range = ZoomSteps.limits(fitScale: fitKeyScale, unitScale: unitScale)
        let target = min(max(scale, range.lowerBound), range.upperBound)
        let anchor = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        viewport = effectiveViewport.zoomed(to: target, anchor: anchor, view: viewSize)
        let shrinkingBelowFit = allowBelowFit && target < fitScale
        if !isFullScreen && !fixedFrame && !shrinkingBelowFit { resizeWindowToImage(zoom: target / unitScale) }
        // Fit only at the fit `\` gives: a window that followed the zoom also holds the image exactly, but calling that
        // fit showed "Fit 50%" for a small image whose fit is 100%, and lost the zoom when the filmstrip resized it.
        let fitKey = fitKeyScale
        if abs(target - fitKey) < fitKey * 0.001 && abs(target - fitScale) < fitScale * 0.001 {
            viewport = fitted(meta.orientedSize, view: viewSize, turns: viewport.quarterTurns)
        }
        clampViewport()
        metalView.setNeedsRender()
        updateStatus()
        if flash && !wasQuiet && !statusBarHoldsZoom { zoomBadge.flash(zoomText) }
        viewportChanged()
    }

    func zoomStep(in zoomIn: Bool, anchor: CGPoint? = nil) {
        let next = ZoomSteps.step(from: effectiveViewport.scale, factor: settings.zoomStep, zoomIn: zoomIn,
                                  fitScale: fitKeyScale, unitScale: unitScale, otherUnitScale: otherUnitScale)
        zoom(to: next, anchor: anchor)
    }

    func fitToWindow() {
        guard let meta else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastFitKey < 0.6 { fixedFrame = false }   // `\` twice: follow the image size again
        lastFitKey = now
        viewport = fitted(meta.orientedSize, view: viewSize, turns: viewport.quarterTurns)
        resizeWindowToImage()
        metalView.setNeedsRender()
        updateStatus()
        if !statusBarHoldsZoom { zoomBadge.flash(zoomText) }
        viewportChanged()
    }

    /// `momentum`: a trackpad pan after the finger lifted (it slows down on its own; SVG tiles look ahead less).
    func pan(by delta: CGVector, momentum: Bool = false) {
        detail.vector.momentum = momentum
        guard meta != nil, !viewport.isFit else { return }
        viewport = viewport.panned(by: delta)
        clampViewport()
        metalView.setNeedsRender()
        viewportChanged()
    }

    func rotate(clockwise: Bool) {
        guard let meta else { return }
        let turns = viewport.quarterTurns + (clockwise ? 1 : 3)
        viewport = fitted(meta.orientedSize, view: viewSize, turns: turns)
        resizeWindowToImage()
        clampViewport()
        metalView.setNeedsRender()
        viewportChanged()
    }

    /// Zoom-dependent work: full-resolution decode and tiles (ViewerController+Detail.swift).
    func viewportChanged() {
        updateDetail()
    }

    var zoomText: String {
        let scale = viewport.isFit ? effectiveViewport.scale : viewport.scale
        var text = Format.percent(scale / unitScale * 100)
        if viewport.isFit { text = String(localized: "status.fit", defaultValue: "Fit") + " " + text }
        // At the other unit's 100% (unless it is this one's, on a screen drawn at 1×): "67% (100% Pixel)". Point and
        // Pixel stay untranslated, as in Settings.
        let other = otherUnitScale
        if abs(scale - other) < other * 0.001 && abs(other - unitScale) > unitScale * 0.001 {
            text += " (\(Format.percent(100)) " + (settings.renderUnit.other == .pixel ? "Pixel" : "Point") + ")"
        }
        return text
    }

    // MARK: Commands

    func perform(_ command: Command) {
        if command == .showShortcuts {
            ShortcutsPanel.shared.toggle(over: window)
            return
        }
        if command == .quit { NSApp.terminate(nil); return }
        if command == .escape && (fullScreenTransition || gallery.animation != nil) { pendingEscape = true; return }
        if galleryOpen {
            switch command {
            case .next: selectCell(gallery.selected + 1)
            case .previous: selectCell(gallery.selected - 1)
            case .first: selectCell(0)
            case .last: selectCell(gallery.entries.count - 1)
            case .escape:
                // The info panel is left alone: I or ⌘I closes it (docs/UI_SPEC.md §6). The filter field goes first:
                // Esc clears its text, then closes it, then leaves the gallery (docs/UI_SPEC.md §8).
                if gallery.filterShown {
                    if gallery.filterText.isEmpty { showFilterField(false) } else { setGalleryFilter("") }
                } else {
                    leaveGalleryToOrigin()
                }
            case .toggleGallery: openSelectedCell()
            case .filter: showFilterField(true, focus: true)
            case .clearFilter:
                setGalleryFilter("")
                showFilterField(false)
            case .toggleInfo: toggleInfo()
            case .zoomIn: changeColumns(by: -1)
            case .zoomOut: changeColumns(by: 1)
            case .toggleFullScreen: toggleFullScreen()
            default: break
            }
            return
        }
        let panStep = max(viewSize.width, viewSize.height) * 0.1
        switch command {
        case .zoomIn: zoomStep(in: true)
        case .zoomOut: zoomStep(in: false)
        case .actualSize: zoom(to: unitScale)
        case .fit: fitToWindow()
        case .panLeft: pan(by: CGVector(dx: panStep, dy: 0))
        case .panRight: pan(by: CGVector(dx: -panStep, dy: 0))
        case .panUp: pan(by: CGVector(dx: 0, dy: panStep))
        case .panDown: pan(by: CGVector(dx: 0, dy: -panStep))
        case .rotateLeft: rotate(clockwise: false)
        case .rotateRight: rotate(clockwise: true)
        case .toggleFullScreen: toggleFullScreen()
        case .followImageSize:
            fixedFrame = false
            resizeWindowToImage()
            metalView.setNeedsRender()
        case .copyImage: copyImage()
        case .copyPath:
            guard let url = currentURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        case .revealInFinder:
            if let url = currentURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .escape:
            // The info panel is left alone: I closes it, and it goes with the window (docs/UI_SPEC.md §6).
            // `performClose` works with the traffic lights hidden too (ViewerWindow).
            if isFullScreen { toggleFullScreen() } else { window.performClose(nil) }
        case .next: navigate(by: 1, animated: true)
        case .previous: navigate(by: -1, animated: true)
        case .first: go(to: 0, direction: 1)
        case .last: go(to: nav.entries.count - 1, direction: -1)
        case .moveToTrash: moveCurrentToTrash()
        case .toggleFilmstrip: toggleFilmstrip()
        case .toggleGallery: toggleGallery()
        case .toggleStretch: toggleStretch()
        case .togglePlayback: toggleAnimationPlayback()
        case .previousFrame: stepAnimation(by: -1)
        case .nextFrame: stepAnimation(by: 1)
        case .toggleInfo: toggleInfo()
        case .filter: editFilter()
        case .clearFilter: clearFilter()
        case .showShortcuts, .quit: break
        }
    }

    /// The system tells `windowWill…FullScreen` a moment after the request: a second Esc in that moment would
    /// toggle again (and be dropped). The transition counts from the request; if the system never starts one
    /// (the window cannot change), it ends by itself.
    private func toggleFullScreen() {
        fullScreenTransition = true
        window.toggleFullScreen(nil)
        fullScreenRequest += 1
        let request = fullScreenRequest
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Tuning.fullScreenRequestTimeout))
            guard let self, request == fullScreenRequest, !fullScreenStarted else { return }
            fullScreenTransition = false
        }
    }

    func runPendingEscape() {
        guard pendingEscape, !fullScreenTransition, gallery.animation == nil else { return }
        pendingEscape = false
        perform(.escape)
    }

    private func copyImage() {
        guard let url = currentURL else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([url as NSURL])
        // Very large files are copied as a file reference only, never decoded in full for the clipboard.
        guard (meta?.storedSize.megapixels ?? 0) <= 100 else { return }
        // The pixels follow from a background decode (never on the main thread): the file reference is on the
        // clipboard at once, the picture joins it unless something else was copied meanwhile.
        let change = board.changeCount
        scheduler.submit(.background, priority: .high, work: { _ in
            try ImageIODecoder.fullDecode(url).encoded(as: .tiff)
        }, completion: { result in
            guard case .success(let tiff) = result, board.changeCount == change else { return }
            let picture = NSPasteboardItem()
            picture.setData(tiff, forType: .tiff)
            board.clearContents()
            board.writeObjects([picture, url as NSURL])
        })
    }

    // MARK: Status bar

    /// Status bar items in priority order (docs/UI_SPEC.md §2.3).
    func updateStatus() {
        var items: [String] = []
        if isFullScreen, let url = currentURL { items.append(url.lastPathComponent) }
        if let position = positionText { items.append(position) }
        if nav.filter.isActive { items.append(String(localized: "status.filter", defaultValue: "Filter: “\(nav.filter.text)”")) }
        if let meta {
            items.append("\(meta.orientedSize.width)×\(meta.orientedSize.height)")
            items.append(Format.bytes(meta.fileSize))
            items.append(zoomText)
        }
        if let info {
            if let date = info.dateTaken ?? info.dateModified {
                items.append(date.formatted(date: .numeric, time: .shortened))
            }
            if let exposure = info.exposureSummary { items.append(exposure) }
            if let camera = info.camera { items.append(camera) }
        }
        if isLoading { items.append(String(localized: "status.loading", defaultValue: "loading…")) }
        if let note = detailStatus { items.append(note) }
        if let frames = animationStatus { items.append(frames) }
        if let lastError, meta == nil { items.append(lastError) }
        statusBar.update(items: items)
        noteZoomShown()
        updateLoadingSpinner()
        updateInfoModel()
    }

    /// Whatever changed the zoom shown for this image (a key, the filmstrip, full screen, the window resized at fit),
    /// the badge says so unless the status bar is kept on screen (docs/UI_SPEC.md §2.3).
    private func noteZoomShown() {
        let text = meta == nil ? nil : zoomText
        defer { shownZoom = text }
        guard let text, let shownZoom, text != shownZoom, !quietZoom, !galleryOpen, !statusBarHoldsZoom else { return }
        zoomBadge.flash(text)
    }

    /// "12/384".
    var positionText: String? {
        guard nav.entries.count > 1, let i = nav.index else { return nil }
        return "\(i + 1)/\(nav.entries.count)"
    }

    // MARK: Settings

    private func observeSettings() {
        withObservationTracking({
            _ = settings.renderUnit
            _ = settings.titleBar
            _ = settings.statusBar
            _ = settings.clickPinsStatusBar
            _ = settings.barClearGlass
            _ = settings.barTint
            _ = settings.background
            _ = settings.filmstrip
            _ = settings.filmstripThumb
            _ = settings.thumbnailMemoryMB
            _ = settings.tileMemoryMB
            _ = settings.sortFollowsFinder
            _ = settings.sortKey
            _ = settings.sortAscending
        }, onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.applySettings()
                self.observeSettings()
            }
        })
    }

    /// The column count in Settings resizes the open gallery at once. Apart from the other settings: the
    /// gallery's own pinch and ⌘± change this value too.
    private func observeGalleryColumns() {
        withObservationTracking({ _ = settings.galleryColumns; _ = settings.galleryShowNames }, onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.galleryOpen, self.gallery.layoutColumns != self.settings.galleryColumns
                    || self.gallery.layout?.caption != self.galleryCaption {
                    self.rebuildGalleryLayout(keepAnchor: self.gallery.selected)
                }
                self.observeGalleryColumns()
            }
        })
    }

    /// The translucent background's sliders repaint only the background while they are dragged.
    private func observeBackdrop() {
        withObservationTracking({
            _ = settings.backdropOpacity
            _ = settings.backdropBrightness
        }, onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.settings.background == .translucent { self.applyBackground() }
                self.observeBackdrop()
            }
        })
    }

    func applySettings() {
        let sort = "\(settings.sortFollowsFinder)/\(settings.sortKey.rawValue)/\(settings.sortAscending)"
        if sort != appliedSort {
            appliedSort = sort
            rescanFolder()
        }
        applyMemoryBudgets()
        if settings.filmstrip == .always { showFilmstrip() } else if !strip.pinned { hideFilmstrip() }
        if filmstripVisible { showFilmstrip() }
        applyBackground()
        // Keeps the zoom the user chose: an unrelated option (bar tint, cache size) must not snap it back to fit.
        resizeWindowToImage(zoom: viewport.isFit ? nil : viewport.scale / unitScale)
        if !settings.clickPinsStatusBar || settings.statusBar != .onHover { statusPinned = false }
        updateTitleBarVisibility()
        updateStatusVisibility()
        updateStatus()
        metalView.setNeedsRender()
    }

    // MARK: Window delegate

    /// The chosen background on every layer behind the picture, not only the Metal clear color: the window, the
    /// content view and the Metal layer show through while the window resizes or before a frame is drawn, and
    /// black there made a gray background flash black on image changes.
    /// The translucent background shows the windows behind through a blur under a gray fill; in full screen nothing
    /// is behind the window, so the fill is shown opaque there (docs/UI_SPEC.md §10). `fullScreen` overrides the
    /// state during a transition.
    /// The window stays opaque even then: a `.behindWindow` effect view samples the windows behind an opaque window
    /// just the same, and a non-opaque titled window made WindowServer recompute its shadow from the content on
    /// every frame (about 50–100% GPU on an M1 driving 5K, measured; Quick Look's window is opaque too).
    func applyBackground(fullScreen: Bool? = nil) {
        OverlayBackground.apply(.init(clearGlass: settings.barClearGlass, tint: settings.barTint))
        let translucent = settings.background == .translucent && !(fullScreen ?? isFullScreen)
        setBackdrop(visible: translucent)
        if translucent { backdrop?.apply(brightness: settings.backdropBrightness, opacity: settings.backdropOpacity) }
        metalView.transparent = translucent
        window.isOpaque = true
        if translucent {
            // Never seen: the effect view covers the whole content. Any color with alpha < 1 would make AppKit treat
            // the window as non-opaque again.
            window.backgroundColor = .black
            content.layer?.backgroundColor = NSColor.clear.cgColor
        } else {
            let rgb = settings.solidBackgroundRGB
            metalView.clearColor = SIMD4(rgb.x, rgb.y, rgb.z, 1)
            // Drawable is plain 8-bit Display P3 (not sRGB-encoded), so the same numbers give the same color.
            let color = NSColor(displayP3Red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
            window.backgroundColor = color
            content.layer?.backgroundColor = color.cgColor
            metalView.layer?.backgroundColor = color.cgColor
        }
        window.invalidateShadow()
        messageView.onLightBackground = settings.backgroundIsLight
        metalView.setNeedsRender()
    }

    /// Blur of what is behind the window, under the picture (the translucent background).
    private func setBackdrop(visible: Bool) {
        if visible, backdrop == nil {
            let view = Backdrop(frame: content.bounds)
            view.autoresizingMask = [.width, .height]
            content.addSubview(view, positioned: .below, relativeTo: metalView)
            backdrop = view
        }
        backdrop?.isHidden = !visible
    }

    func windowDidResize(_ notification: Notification) {
        layoutOverlays()
        galleryResized()
        if infoShown { layoutInfoPanel() }
        clampViewport()
        // At fit the zoom follows the window (the filmstrip pushing it up, full screen, the info panel).
        if viewport.isFit { updateStatus() }
        metalView.setNeedsRender()
        // More (or less) of the picture is on screen: tiles for it.
        viewportChanged()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if !resizingProgrammatically && !fullScreenTransition && !isFullScreen && meta != nil { fixedFrame = true }
    }

    /// With a toolbar, full screen keeps the title bar on screen unless told to hide it with the menu bar; it then
    /// slides down with the traffic lights when the pointer reaches the top (docs/UI_SPEC.md §2.1).
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = [])
        -> NSApplication.PresentationOptions {
        proposedOptions.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
    }

    // In full screen the system reveals the title bar at the top of the screen: its buttons must be visible.
    func windowWillEnterFullScreen(_ notification: Notification) {
        fullScreenTransition = true
        fullScreenStarted = true
        setVisible(titleBar, false, animated: false)
        window.setTrafficLightsHidden(false)
        window.titleVisibility = .visible
        updateWindowTitle(fullScreen: true)
        applyBackground(fullScreen: true)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        fullScreenTransition = true
        fullScreenStarted = true
        window.titleVisibility = .hidden
        updateWindowTitle(fullScreen: false)
        applyBackground(fullScreen: false)
    }

    /// The system title bar is hidden in a window (the hover title bar shows the name) and shown in full screen,
    /// where it slides down from the top with the file and app name (docs/UI_SPEC.md §2.1).
    func updateWindowTitle(fullScreen: Bool? = nil) {
        let name = currentURL?.lastPathComponent
        if fullScreen ?? isFullScreen, let name {
            window.title = "\(name) — ViVuView"
        } else {
            window.title = name ?? "ViVuView"
        }
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { fullScreenStarted = false; fullScreenTransition = false }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { fullScreenStarted = false; fullScreenTransition = false }

    func windowDidEnterFullScreen(_ notification: Notification) {
        layoutFilmstripInset()
        layoutInfoPanel()
        clampViewport()
        hideChrome()
        // The overlay stays away in full screen, also when it is always shown in a window.
        updateTitleBarVisibility()
        // A hide that ran while the window was still entering full screen made them transparent.
        window.setTrafficLightsHidden(false)
        fullScreenStarted = false
        fullScreenTransition = false
        updateStatus()
        metalView.setNeedsRender()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        // The exit animation's live resize can end just after this; keep ignoring it for a moment.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.fullScreenStarted = false
            self?.fullScreenTransition = false
        }
        updateTitleBarVisibility()
        layoutFilmstripInset()
        layoutInfoPanel()
        resizeWindowToImage()
        updateStatus()
        metalView.setNeedsRender()
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        resizeWindowToImage()
    }

    /// Another screen, or another "looks like" size on this one: Pixel mode's 100% follows the panel (§3).
    func windowDidChangeScreen(_ notification: Notification) {
        unitMayHaveChanged()
    }

    func unitMayHaveChanged() {
        PanelPixels.invalidate()
        guard meta != nil else { return }
        resizeWindowToImage(zoom: viewport.isFit ? nil : viewport.scale / unitScale)
        updateStatus()
        metalView.setNeedsRender()
    }

    // MARK: Scene

    /// At a whole number of device pixels per image pixel (100% Pixel on a screen drawn at its own resolution, 100%
    /// Point on Retina) the picture is drawn on the pixel grid (docs/UI_SPEC.md §3). Not a vector (re-drawn smooth at
    /// every size), nor while a rotation gesture tilts it.
    func pixelGrid(_ vp: Viewport, viewSize: CGSize) -> Viewport? {
        guard let meta, !meta.isVector, fx.liveRotation == 0 else { return nil }
        return vp.onPixelGrid(image: meta.orientedSize, view: viewSize)
    }

    func scene(viewSize: CGSize) -> [Quad] {
        if gallery.isOpen { return galleryScene(viewSize: viewSize) }
        if let transition = fx.transition, transition.inMainView { return transition.quads(viewSize: viewSize) }
        guard let texture, let meta else { return [] }
        var vp = viewport
        if vp.isFit { vp = fitted(meta.orientedSize, view: viewSize, turns: vp.quarterTurns) }
        let grid = pixelGrid(vp, viewSize: viewSize)
        if let grid { vp = grid }
        let size = CGSize(width: Double(meta.orientedSize.width) * vp.scale, height: Double(meta.orientedSize.height) * vp.scale)
        var center = vp.viewPoint(CGPoint(x: Double(meta.orientedSize.width) / 2, y: Double(meta.orientedSize.height) / 2), view: viewSize)
        center.x += bounceOffset
        // Magnified pixels stay crisp squares for photos; a vector being re-drawn is smoothed instead. On the pixel
        // grid a full-resolution texture is copied pixel for pixel.
        let nearest = !meta.isVector && (
            (vp.scale / max(texture.coverage, 0.0001) >= 4 && detail.source == nil)
            || (grid != nil && texture.coverage >= 0.9999))
        let rotation = Double(vp.quarterTurns) * .pi / 2 + fx.liveRotation
        let base = Quad.placed(texture: texture.texture, center: center, size: size, rotation: rotation, viewSize: viewSize,
                               nearest: nearest)
        var quads: [Quad] = []
        if settings.background == .checkerboard && meta.hasAlpha {
            var checker = Quad.placed(texture: nil, center: center, size: size, rotation: rotation, viewSize: viewSize)
            checker.checker = true
            quads.append(checker)
        }
        return quads + [base] + detailQuads(viewport: vp, viewSize: viewSize, pixelGrid: grid != nil)
            + vectorTileQuads(viewport: vp, viewSize: viewSize)
    }

    // MARK: Script support

    func performScriptKey(_ spec: String) throws {
        guard let (key, chars, mods) = KeyBindings.parse(spec) else { throw ScriptError.message("bad key \(spec)") }
        if galleryOpen {
            _ = galleryKey(key, characters: chars, modifiers: mods)
            return
        }
        guard let command = KeyBindings.command(key: key, characters: chars, modifiers: mods, context: keyContext) else {
            throw ScriptError.message("key \(spec) does nothing")
        }
        perform(command)
    }

    func performScriptAction(_ name: String) throws {
        switch name {
        case "hover": mouseMoved()
        case let name where name.hasPrefix("panel-ratio:"):
            // panel-ratio:<r> — panel pixels per device pixel (0.75: a 4K panel at "looks like 2560×1440");
            // panel-ratio:screen — the real screen's.
            let value = name.dropFirst("panel-ratio:".count)
            if value == "screen" {
                panelRatioOverride = nil
            } else {
                guard let ratio = Double(value), ratio > 0 else { throw ScriptError.message("bad \(name)") }
                panelRatioOverride = ratio
            }
            unitMayHaveChanged()
        case "unhover": mouseExited()
        case "click": toggleStatusPin()
        case "thumbs":
            let c = galleryThumbnailCoverage()
            print("thumbs: \(c.shown)/\(c.visible)")
        case "shortcuts-text":
            print(ShortcutTable.text())
        case "menu":
            // Prints the right-click menu (titles, submenu counts).
            guard let menu = contextMenu() else { throw ScriptError.message("no context menu") }
            let titles = menu.items.filter { !$0.isSeparatorItem }.map { item -> String in
                guard let sub = item.submenu else { return item.title }
                return "\(item.title) [\(sub.items.filter { !$0.isSeparatorItem }.count)]"
            }
            print("menu: " + titles.joined(separator: " | "))
        case let name where name.hasPrefix("scroll:"):
            // scroll:[cmd:]<notches> — a mouse wheel turned at the window center.
            let parts = name.split(separator: ":").dropFirst()
            guard let notches = parts.last.flatMap({ Int32($0) }),
                  let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: notches, wheel2: 0, wheel3: 0)
            else { throw ScriptError.message("bad scroll \(name)") }
            if parts.contains("cmd") { cg.flags = .maskCommand }
            guard let event = NSEvent(cgEvent: cg) else { throw ScriptError.message("bad scroll \(name)") }
            scrollWheel(event)
        case let name where name.hasPrefix("window-size:"):
            // window-size:<width>x<height> — resizes the window (points), top-left corner kept, as a drag would.
            let parts = name.dropFirst("window-size:".count).split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2 else { throw ScriptError.message("bad window size \(name)") }
            var frame = window.frame
            frame.origin.y += frame.height - parts[1]
            frame.size = CGSize(width: parts[0], height: parts[1])
            window.setFrame(frame, display: true, animate: false)
        case let name where name.hasPrefix("filter:"):
            // filter:<text> — types into the gallery's filter field (opening it, and the gallery, when needed).
            let text = String(name.dropFirst("filter:".count))
            editFilter()
            setGalleryFilter(text)
        case let name where name.hasPrefix("key-event:"):
            // key-event:<keyCode>:<characters> — a real key event through the keyboard path (other layouts).
            let parts = name.split(separator: ":", maxSplits: 2).map(String.init)
            guard parts.count == 3, let code = UInt16(parts[1]),
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: parts[2],
                                               charactersIgnoringModifiers: parts[2], isARepeat: false, keyCode: code)
            else { throw ScriptError.message("bad key event \(name)") }
            guard keyDown(event) else { throw ScriptError.message("key event \(name) does nothing") }
        case let name where name.hasPrefix("menu-key:"):
            // menu-key:<character> — the main menu item for ⌘<character>, validated and sent to the window as the
            // menu does (a run from a terminal may leave the app inactive, with no key window to send it to).
            let key = String(name.dropFirst("menu-key:".count))
            let items = (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }
            guard let item = items.first(where: { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command }),
                  let action = item.action
            else { throw ScriptError.message("no menu item for ⌘\(key)") }
            guard window.validateMenuItem(item) else { throw ScriptError.message("menu item ⌘\(key) is disabled") }
            guard NSApp.sendAction(action, to: window, from: item) else { throw ScriptError.message("menu item ⌘\(key) does nothing") }
        case let name where name.hasPrefix("menu-state:"):
            // menu-state:<command>:<on|off|disabled> — checks the main menu item after the menu validates it.
            let parts = name.split(separator: ":").map(String.init)
            guard parts.count == 3 else { throw ScriptError.message("bad menu check \(name)") }
            guard let item = Self.mainMenuItem(for: parts[1]) else { throw ScriptError.message("no menu item \(parts[1])") }
            // Validated by the view the menu reaches through the responder chain once the window is key (a run
            // started from a terminal may leave another app active, and then no window is key).
            let enabled = content.validateMenuItem(item)
            let state = !enabled ? "disabled" : item.state == .on ? "on" : "off"
            guard state == parts[2] else { throw ScriptError.message("menu \(parts[1]) is \(state), expected \(parts[2])") }
        case let name where name.hasPrefix("settings-scroll:"):
            // settings-scroll:<points> — a scroll-wheel event over the middle of the settings window, sent through
            // the window like a real one (positive = toward the end). `settings-scrolled` then checks the form moved.
            guard let points = Int32(name.dropFirst("settings-scroll:".count)),
                  let settingsWindow = (NSApp.delegate as? AppDelegate)?.settingsController.window,
                  let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -points, wheel2: 0, wheel3: 0) else {
                throw ScriptError.message("bad settings scroll \(name)")
            }
            // An event made from a CGEvent has no window: its location in the window is the point on screen. Place
            // it so that point is the middle of the form.
            let content = settingsWindow.contentLayoutRect
            cg.location = CGPoint(x: content.midX, y: (NSScreen.screens.first?.frame.height ?? 0) - content.midY)
            guard let event = NSEvent(cgEvent: cg) else { throw ScriptError.message("no scroll event") }
            settingsWindow.sendEvent(event)
        case "settings-scrolled":
            guard let settingsWindow = (NSApp.delegate as? AppDelegate)?.settingsController.window,
                  let clip = SettingsTabController.scrollView(in: settingsWindow.contentView ?? NSView())?.contentView else {
                throw ScriptError.message("no settings form")
            }
            print("settings form scrolled to \(clip.bounds.origin.y)")
            guard clip.bounds.origin.y >= 1 else { throw ScriptError.message("settings form did not scroll") }
        case let name where name.hasPrefix("settings"):
            let tab = SettingsTab(rawValue: String(name.dropFirst("settings".count).drop { $0 == ":" })) ?? .general
            (NSApp.delegate as? AppDelegate)?.showSettings(tab: tab)
        default:
            guard let command = Command(rawValue: name) else { throw ScriptError.message("unknown action \(name)") }
            perform(command)
        }
    }

    private static func mainMenuItem(for command: String) -> NSMenuItem? {
        let items = (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }
        return items.first { $0.representedObject as? String == command }
    }

    func scriptState() -> String {
        let f = window.frame
        return "image=\(currentURL?.lastPathComponent ?? "-") pos=\(positionText ?? "-") size=\(meta.map { "\($0.orientedSize)" } ?? "-") "
            + "scale=\(String(format: "%.4f", effectiveViewport.scale)) zoom=\(zoomText) fit=\(viewport.isFit) "
            + "grid=\(pixelGrid(effectiveViewport, viewSize: viewSize) != nil) statusZoom=\(statusBar.items.contains(zoomText) ? "current" : "stale") badge=\(!zoomBadge.isHidden && zoomBadge.alphaValue > 0) "
            + "turns=\(viewport.quarterTurns) window=\(Int(f.width))x\(Int(f.height)) fixed=\(fixedFrame) "
            + "status=\(statusBarShown) titlebar=\(titleBarShown) gallery=\(galleryOpen ? "open" : "closed") sel=\(gallery.selected + 1) cols=\(settings.galleryColumns) "
            + "detail=\(detailDescription) anim=\(animationStatus ?? "-") info=\(infoShown ? "open" : "closed") infoSide=\(infoSide) centered=\(isCentered) "
            + "filter=[\(nav.filter.text)] cells=\(gallery.entries.count) field=\(gallery.filterShown ? "shown" : "hidden") "
            + "names=\((gallery.layout?.caption ?? 0) > 0) chip=[\(titleBar.filter ?? "")] "
            + "filmstrip=\(filmstripVisible ? "shown" : "hidden") stripCentered=\(filmstripVisible ? "\(strip.panel?.isCenteredOnCurrent == true)" : "-") transition=\(isTransitioning ? "running" : "idle") alpha=\(window.alphaValue) "
            + "error=\(lastError ?? "-") fullscreen=\(isFullScreen) "
            + "title=[\(window.titleVisibility == .visible ? window.title : "")] statusbar=[\(statusBar.items.joined(separator: " · "))] spinner=\(loadingSpinner.isShown) shortcuts=\(ShortcutsPanel.shared.isShown) "
            + "order=\(nav.order.map { "\(nav.orderFromFinder ? "finder" : "app"):\($0)" } ?? "-")"
    }

    /// The window is in the middle of the screen (scripts), within a point.
    private var isCentered: Bool {
        abs(window.frame.midX - screenFrame.midX) <= 1 && abs(window.frame.midY - screenFrame.midY) <= 1
    }

    /// Where the info panel window is against the viewer window (scripts): right, left, over (covering its edge), -.
    private var infoSide: String {
        guard let panel = infoPanelState.window, panel.isVisible else { return "-" }
        if panel.frame.minX >= window.frame.maxX { return "right" }
        if panel.frame.maxX <= window.frame.minX { return "left" }
        return "over"
    }

    var detailDescription: String {
        if detail.source != nil { return "tiles(\(detail.tiles.count))" }
        if detail.isBuilding { return "building" }
        if let texture, meta?.isVector == true {
            return "vector(\(max(texture.texture.width, texture.texture.height)))" + (detail.vector.active ? "+tiles(\(vectorTilesShown))" : "")
        }
        if let texture, texture.coverage >= 0.999 { return "full" }
        return "screen"
    }

    /// The window content as an image: the Metal scene with the visible overlays drawn on top.
    func snapshot() -> NSBitmapImageRep? {
        let bounds = content.bounds
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // The translucent background's blur does not render into bitmaps: a gray stand-in shows where it is.
        let rgb = backdrop?.isHidden == false
            ? Backdrop.standIn(brightness: settings.backdropBrightness, opacity: settings.backdropOpacity)
            : settings.solidBackgroundRGB
        NSColor(displayP3Red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1).setFill()
        bounds.fill()
        if let scene = metalView.snapshotImage() {
            NSGraphicsContext.current?.cgContext.draw(scene, in: metalView.frame)
        }
        for overlay in content.subviews where overlay !== metalView && overlay !== backdrop && !overlay.isHidden && overlay.alphaValue > 0 {
            // Glass does not render into bitmaps; draw a dark stand-in behind the overlay's contents.
            if overlay === titleBar || overlay === statusBar {
                NSColor(white: 0.12, alpha: 0.85).setFill()
                overlay.frame.fill()
            }
            guard let overlayRep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
            overlay.cacheDisplay(in: overlay.bounds, to: overlayRep)
            overlayRep.draw(in: overlay.frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
