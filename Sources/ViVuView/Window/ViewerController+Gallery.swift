import AppKit
import QuartzCore
import ViVuCore
import ViVuRender

/// Gallery state (docs/UI_SPEC.md §8).
@MainActor
final class GalleryState {
    var isOpen = false
    var layout: MasonryLayout?
    /// The column count setting `layout` was built with.
    var layoutColumns = 0
    /// Content offset from the top, points.
    var scroll: Double = 0
    var selected = 0
    var hovered: Int?
    /// The cells: the folder's files that match the filter typed in the gallery (all of them without one).
    /// Cell indices (`selected`, `hovered`, the layout) are indices into this list, not into `nav.entries`.
    var entries: [FolderEntry] = []
    /// Image shown when the gallery opened (Esc / G go back to it).
    var openedFromURL: URL?
    /// Filter by name (docs/UI_SPEC.md §8): what is typed in the field over the grid. Applied to the viewer when
    /// an image is opened from the gallery.
    var filterText = ""
    var filterShown = false
    var filterField: GalleryFilterField?
    /// "No images match" over the empty grid.
    var emptyView: MessageView?
    var captions: GalleryCaptions?
    var savedFrame: CGRect?
    var animation: (start: CFTimeInterval, entering: Bool, index: Int, from: CGRect, to: CGRect, done: () -> Void)?
    var pinchAccumulated = 0.0
    var header: GalleryHeader?
    /// Content size the window is about to grow to while the gallery opens (the grid is laid out for it first).
    var upcomingViewSize: CGSize?
}

extension ViewerController {
    /// Same height as the main window's title bar, with the traffic lights in it (docs/UI_SPEC.md §8).
    var galleryHeaderHeight: Double { Double(window.titleBarHeight) }

    var galleryOpen: Bool { gallery.isOpen }

    /// Content area width/height in points.
    private var galleryViewSize: CGSize { gallery.upcomingViewSize ?? content.bounds.size }

    /// The grid starts under the bar, and under the filter field while it is shown.
    var galleryTopInset: Double { galleryHeaderHeight + (gallery.filterShown ? GalleryFilterField.rowHeight : 0) }

    /// Space for the file name under each picture: none when names are off or the columns too narrow for them.
    var galleryCaption: Double {
        let width = MasonryLayout.columnWidth(columns: settings.galleryColumns, width: galleryViewSize.width)
        return settings.galleryShowNames && width >= Tuning.galleryCaptionMinColumnWidth ? Tuning.galleryCaptionHeight : 0
    }

    private func galleryURL(_ i: Int) -> URL { gallery.entries[i].url }

    /// Cell of the image the gallery was opened from, when it matches the filter.
    var galleryOrigin: Int? {
        gallery.openedFromURL.flatMap { url in gallery.entries.firstIndex { $0.url == url } }
    }

    func rebuildGalleryLayout(keepAnchor anchor: Int? = nil) {
        let oldY = anchor.flatMap { a in gallery.layout.flatMap { a < $0.count ? Double($0.frames[a].minY) - gallery.scroll : nil } }
        let aspects = gallery.entries.map { thumbs.aspect(for: $0.url) }
        let layout = MasonryLayout(aspects: aspects, width: galleryViewSize.width, columns: settings.galleryColumns,
                                   top: galleryTopInset, caption: galleryCaption)
        gallery.layout = layout
        gallery.layoutColumns = settings.galleryColumns
        if let anchor, let oldY, anchor < layout.count {
            gallery.scroll = layout.clampScroll(Double(layout.frames[anchor].minY) - oldY, height: galleryViewSize.height)
        } else {
            gallery.scroll = layout.clampScroll(gallery.scroll, height: galleryViewSize.height)
        }
        requestGalleryThumbnails()
        metalView.setNeedsRender()
    }

    // MARK: Open / close

    func toggleGallery() {
        if gallery.isOpen { openSelectedCell() } else { openGallery() }
    }

    /// G in the gallery: the selected picture, like Enter (G in the viewer opens the gallery at the current image,
    /// so G goes back and forth between a picture and its cell). With no cell to open (nothing matches the
    /// filter), back to where the gallery was opened from, as Esc does.
    func openSelectedCell() {
        if gallery.entries.indices.contains(gallery.selected) { closeGallery(opening: gallery.selected) } else { leaveGalleryToOrigin() }
    }

    /// Esc: back to the image the gallery was opened from. The filter typed so far applies to the viewer; when
    /// it leaves that image out, the selected cell opens instead.
    func leaveGalleryToOrigin() {
        if let origin = galleryOrigin {
            closeGallery(opening: origin)
        } else if gallery.entries.indices.contains(gallery.selected) {
            closeGallery(opening: gallery.selected)
        } else {
            setGalleryFilter("")
            if let origin = galleryOrigin { closeGallery(opening: origin) } else { dismissGalleryNow() }
        }
    }

    func openGallery() {
        guard !gallery.isOpen, let index = nav.index, !nav.entries.isEmpty else { return }
        finishTransitionNow()
        let fromScreen = currentImageScreenRect()
        gallery.isOpen = true
        // The viewer's list, filter included: cell i is image i.
        gallery.entries = nav.entries
        gallery.filterText = nav.filter.text
        gallery.openedFromURL = nav.currentURL
        gallery.selected = index
        gallery.hovered = nil
        strip.suppressed = true
        hideFilmstrip()
        hideChrome()
        updateTitleBarVisibility()
        setVisible(statusBar, false, animated: false)
        setVisible(zoomBadge, false, animated: false)
        showGalleryHeader(true)
        window.setTrafficLightsHidden(false)
        // The panel steps aside for the grid; I shows it over the grid (docs/UI_SPEC.md §9).
        infoPanelState.shownInGallery = false
        defer { layoutInfoPanel() }
        // The grid and the zoom are set up for the size the window grows to before it grows: the frame drawn with
        // the resize is then the zoom's first one (the picture where it was), not a black frame or the last grid.
        let full = isFullScreen ? nil : ((window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame)
        let content = full.map { window.contentRect(forFrameRect: $0) }
        gallery.upcomingViewSize = content?.size
        defer { gallery.upcomingViewSize = nil }
        // A filtered viewer opens the gallery with its filter in the field (docs/UI_SPEC.md §8).
        showFilterField(nav.filter.isActive, rebuild: false)
        rebuildGalleryLayout()
        guard let layout = gallery.layout else { return }
        gallery.scroll = layout.clampScroll(Double(layout.frames[index].midY) - galleryViewSize.height / 2, height: galleryViewSize.height)
        updateGalleryHeader()
        // Where the picture is on screen, in the grown window's coordinates (y down).
        let from = fromScreen.map { screen in
            content.map { CGRect(x: screen.minX - $0.minX, y: $0.maxY - screen.maxY, width: screen.width, height: screen.height) }
                ?? viewRect(fromScreen: screen)
        } ?? cellRectInView(index)
        startGalleryAnimation(entering: true, index: index, from: from, to: cellRectInView(index)) {}
        if let full {
            gallery.savedFrame = window.frame
            window.setFrame(full, display: true, animate: false)
        }
    }

    /// Leaves the gallery showing image `index` (the selected cell zooms up into the viewer).
    func closeGallery(opening index: Int) {
        guard gallery.isOpen, gallery.entries.indices.contains(index) else { return }
        let size = thumbs.sizes[galleryURL(index)] ?? meta?.orientedSize ?? PixelSize(width: 3, height: 2)
        var targetScreen: CGRect
        if isFullScreen {
            let fit = Transition.aspectFit(size.cgSize, in: CGRect(origin: .zero, size: galleryViewSize))
            targetScreen = window.convertToScreen(content.convert(flip(fit), to: nil))
        } else {
            let center = gallery.savedFrame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: window.frame.midX, y: window.frame.midY)
            // Where resizeWindowToImage will put the window: room kept for the info panel and the filmstrip.
            let available = availableFrame
            let windowSize = WindowSizing.contentSize(image: size.cgSize, pointsPerPixel: pointsPerPixel,
                                                      available: available.size, minimum: ViewerWindow.minimumSize)
            let frame = fixedFrame ? (gallery.savedFrame ?? window.frame)
                                   : WindowSizing.frame(size: windowSize, center: center, available: available)
            targetScreen = Transition.aspectFit(size.cgSize, in: frame)
            gallery.savedFrame = frame
        }
        let to = viewRect(fromScreen: targetScreen)
        startGalleryAnimation(entering: false, index: index, from: cellRectInView(index), to: to) { [weak self] in
            self?.finishClosingGallery(index)
        }
    }

    /// Back to the viewer's window and chrome.
    private func leaveGallery() {
        gallery.isOpen = false
        gallery.animation = nil
        thumbs.want([], client: "gallery")
        gallery.filterShown = false
        gallery.filterField?.isHidden = true
        gallery.emptyView?.isHidden = true
        gallery.captions?.removeAll()
        window.makeFirstResponder(content)
        showGalleryHeader(false)
        updateTitleBarVisibility()
        strip.suppressed = false
        if !isFullScreen, let frame = gallery.savedFrame { window.setFrame(frame, display: false, animate: false) }
    }

    /// Leaves the gallery at once, without the zoom animation and without changing image (another file is
    /// being opened, or the folder has no images left).
    func dismissGalleryNow() {
        guard gallery.isOpen else { return }
        leaveGallery()
        updateStatusVisibility()
        layoutInfoPanel()
        metalView.setNeedsRender()
    }

    /// The file list changed under the open gallery: the layout holds one cell per entry and must follow, or
    /// drawing indexes past the end of the new list.
    func galleryFolderChanged() {
        guard gallery.isOpen else { return }
        guard !nav.all.isEmpty else { dismissGalleryNow(); return }
        let selectedURL = gallery.entries.indices.contains(gallery.selected) ? gallery.entries[gallery.selected].url : nil
        let animatedURL = gallery.animation.flatMap { gallery.entries.indices.contains($0.index) ? gallery.entries[$0.index].url : nil }
        gallery.entries = NameFilter(gallery.filterText).apply(nav.all)
        let count = gallery.entries.count
        if gallery.animation != nil {
            gallery.animation?.index = animatedURL.flatMap { url in gallery.entries.firstIndex { $0.url == url } }
                ?? min(gallery.animation?.index ?? 0, max(count - 1, 0))
        }
        gallery.selected = selectedURL.flatMap { url in gallery.entries.firstIndex { $0.url == url } } ?? max(0, min(gallery.selected, count - 1))
        // The image the gallery came from is gone: the viewer moved to its neighbour, which Esc now goes back to.
        if let origin = gallery.openedFromURL, !nav.all.contains(where: { $0.url == origin }) { gallery.openedFromURL = nav.currentURL }
        gallery.hovered = nil
        rebuildGalleryLayout()
        updateGalleryHeader()
        updateGalleryFilterInfo()
    }

    private func finishClosingGallery(_ index: Int) {
        let url = gallery.entries.indices.contains(index) ? gallery.entries[index].url : nil
        leaveGallery()
        // The filter typed in the gallery now limits the viewer's browsing too (docs/UI_SPEC.md §8).
        if let url { applyFilter(NameFilter(gallery.filterText), showing: url) } else { resizeWindowToImage() }
        clampViewport()
        metalView.renderNow(synchronously: true)
        updateStatusVisibility()
        layoutInfoPanel()
    }

    // MARK: Animation

    private func startGalleryAnimation(entering: Bool, index: Int, from: CGRect, to: CGRect, done: @escaping () -> Void) {
        gallery.animation = (CACurrentMediaTime(), entering, index, from, to, done)
        metalView.animationStep = { [weak self] now in
            guard let self, let a = gallery.animation else { return false }
            if now - a.start >= Tuning.galleryAnimation {
                // The animation stays (drawn at its end) until `done` runs: cleared here, the frame drawn in between
                // showed the whole grid again for a moment at the end of closing.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if gallery.animation?.start == a.start { gallery.animation = nil }
                    a.done()
                    runPendingEscape()
                }
                return false
            }
            return true
        }
        metalView.startAnimating()
    }

    private var galleryAnimationProgress: Double {
        guard let a = gallery.animation else { return 1 }
        return Transition.easeOut((CACurrentMediaTime() - a.start) / Tuning.galleryAnimation)
    }

    // MARK: Geometry helpers

    /// The picture of cell `i` in view points (y down), scrolled; the file name goes under it.
    func cellRectInView(_ i: Int) -> CGRect {
        guard let layout = gallery.layout, i < layout.count else { return .zero }
        return layout.imageFrame(i).offsetBy(dx: 0, dy: -gallery.scroll)
    }

    /// The whole cell `i` in view points: the picture and its file name (the selection ring goes around both).
    private func cellFrameInView(_ i: Int) -> CGRect {
        guard let layout = gallery.layout, i < layout.count else { return .zero }
        return layout.frames[i].offsetBy(dx: 0, dy: -gallery.scroll)
    }

    /// Screen rect (y up) → content view points (y down).
    func viewRect(fromScreen rect: CGRect) -> CGRect {
        let inWindow = window.convertFromScreen(rect)
        let local = content.convert(inWindow, from: nil)
        return flip(local)
    }

    /// Flips a rect between y-up content coordinates and y-down view coordinates.
    private func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
    }

    /// The picture currently shown in the viewer, in screen coordinates.
    func currentImageScreenRect() -> CGRect? {
        guard let meta, texture != nil else { return nil }
        let vp = effectiveViewport
        let scale = metalView.backingScale
        let shown = Viewport.rotatedSize(meta.orientedSize, quarterTurns: vp.quarterTurns)
        let size = CGSize(width: shown.width * vp.scale / scale, height: shown.height * vp.scale / scale)
        let c = vp.viewPoint(CGPoint(x: Double(meta.orientedSize.width) / 2, y: Double(meta.orientedSize.height) / 2), view: viewSize)
        let topLeft = CGRect(x: c.x / scale - size.width / 2, y: c.y / scale - size.height / 2, width: size.width, height: size.height)
        return window.convertToScreen(content.convert(flip(topLeft), to: nil))
    }

    // MARK: Drawing

    func galleryScene(viewSize: CGSize) -> [Quad] {
        guard let layout = gallery.layout else { return [] }
        let scale = metalView.backingScale
        let p = galleryAnimationProgress
        let animation = gallery.animation
        let cellAlpha = animation.map { $0.entering ? p : 1 - p } ?? 1
        var quads: [Quad] = []
        let height = galleryViewSize.height
        for i in layout.visible(y0: gallery.scroll, y1: gallery.scroll + height) {
            if animation?.index == i { continue }   // drawn separately below
            let r = cellRectInView(i)
            let selected = i == gallery.selected && animation == nil
            quads.append(cellQuad(i, rect: r, scale: scale, viewSize: viewSize, alpha: cellAlpha))
            if selected {
                let f = cellFrameInView(i)
                let px = CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)
                quads.append(SelectionRing.quad(around: px, cornerRadius: Tuning.galleryCornerRadius, scale: scale, viewSize: viewSize,
                                                alpha: Float(cellAlpha)))
            }
            if layout.caption > 0, let caption = captionQuad(i, under: r, scale: scale, viewSize: viewSize,
                                                             alpha: cellAlpha, selected: i == gallery.selected) {
                quads.append(caption)
            }
        }
        if let a = animation, gallery.entries.indices.contains(a.index) {
            let r = Transition.lerp(a.from, a.to, p)
            // The flying picture: the viewer's sharp texture when it is the current image, else the thumbnail.
            let tex = (a.index == nav.index ? texture : nil) ?? thumbs.texture(for: galleryURL(a.index))
            if let tex {
                let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
                let radius = Float(Tuning.galleryCornerRadius * scale * (a.entering ? p : 1 - p))
                quads.append(Quad.placed(texture: tex.texture, center: CGPoint(x: px.midX, y: px.midY), size: px.size,
                                         viewSize: viewSize, uvRect: cropUV(tex, aspect: r.width / max(r.height, 1)),
                                         cornerRadius: radius))
            }
        }
        return quads
    }

    /// The file name under the picture `r`, centered: white, dark on a light background.
    private func captionQuad(_ i: Int, under r: CGRect, scale: Double, viewSize: CGSize, alpha: Double, selected: Bool) -> Quad? {
        if gallery.captions == nil { gallery.captions = GalleryCaptions(renderer: renderer) }
        guard let texture = gallery.captions?.texture(for: gallery.entries[i].name, width: r.width, scale: scale) else { return nil }
        let size = CGSize(width: texture.width, height: texture.height)
        // On whole pixels so the text stays sharp; a few points below the picture. The texture is the column's
        // width with the name centered in it.
        let origin = CGPoint(x: (r.minX * scale).rounded(), y: ((r.maxY + 4) * scale).rounded())
        let gray: Float = settings.backgroundIsLight ? 0.08 : 1
        let a = Float(alpha)
        return Quad.placed(texture: texture, center: CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2), size: size,
                           viewSize: viewSize, color: SIMD4(gray * a, gray * a, gray * a, a), nearest: true)
    }

    /// The picture of cell `i`; the selected one gets the ring drawn around the whole cell (SelectionRing), the
    /// only mark in the grid.
    private func cellQuad(_ i: Int, rect r: CGRect, scale: Double, viewSize: CGSize, alpha: Double) -> Quad {
        let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
        let a = Float(alpha)
        let radius = Float(Tuning.galleryCornerRadius * scale)
        if let tex = thumbs.texture(for: galleryURL(i)) {
            return Quad.placed(texture: tex.texture, center: CGPoint(x: px.midX, y: px.midY), size: px.size, viewSize: viewSize,
                               uvRect: cropUV(tex, aspect: r.width / max(r.height, 1)), color: SIMD4(a, a, a, a), cornerRadius: radius)
        }
        let g = Float(0.2) * a
        return Quad.placed(texture: nil, center: CGPoint(x: px.midX, y: px.midY), size: px.size, viewSize: viewSize,
                           color: SIMD4(g, g, g * 1.1, a), cornerRadius: radius)
    }

    /// Centered crop of a texture to `aspect` (cells clamp very tall or wide pictures).
    private func cropUV(_ tex: DecodedTexture, aspect: Double) -> CGRect {
        let t = Double(tex.texture.width) / Double(max(1, tex.texture.height))
        if t > aspect * 1.01 { let w = aspect / t; return CGRect(x: (1 - w) / 2, y: 0, width: w, height: 1) }
        if t < aspect / 1.01 { let h = t / aspect; return CGRect(x: 0, y: (1 - h) / 2, width: 1, height: h) }
        return CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// Visible gallery cells that have their thumbnail, and all visible cells (scripts: `action thumbs`).
    func galleryThumbnailCoverage() -> (shown: Int, visible: Int) {
        guard gallery.isOpen, let layout = gallery.layout else { return (0, 0) }
        let cells = layout.visible(y0: gallery.scroll, y1: gallery.scroll + galleryViewSize.height)
        return (cells.filter { thumbs.texture(for: galleryURL($0)) != nil }.count, cells.count)
    }

    func requestGalleryThumbnails() {
        guard gallery.isOpen, let layout = gallery.layout else { return }
        let h = galleryViewSize.height
        let middle = gallery.scroll + h / 2
        let cells = layout.visible(y0: gallery.scroll - h / 2, y1: gallery.scroll + 1.5 * h)
            .sorted { abs(Double(layout.frames[$0].midY) - middle) < abs(Double(layout.frames[$1].midY) - middle) }
        thumbs.want(cells.map(galleryURL), client: "gallery")
    }

    // MARK: Input

    func galleryKeyDown(_ event: NSEvent) -> Bool {
        galleryKey(KeyBindings.Key(event: event), characters: event.charactersIgnoringModifiers ?? "",
                   shortcut: KeyBindings.shortcutCharacters(event), modifiers: event.modifierFlags)
    }

    /// `chars` are what the key types (the filter field takes them as typed, in any script); `shortcut` is the same
    /// key read on the Latin layout (G, ⌘+, ?).
    func galleryKey(_ key: KeyBindings.Key, characters chars: String, shortcut: String? = nil,
                    modifiers: NSEvent.ModifierFlags) -> Bool {
        let shortcut = shortcut ?? chars
        let cmd = modifiers.contains(.command)
        // Esc is never lost: pressed during the zoom into or out of the gallery, it runs when that ends.
        if key == .escape { perform(.escape); return true }
        guard let layout = gallery.layout, gallery.animation == nil else { return true }
        // While the filter field is shown, what is typed goes into it (also when the grid has the focus, and for
        // scripts); the arrows, Enter and Page keys still move in the grid (docs/UI_SPEC.md §8).
        if gallery.filterShown, !cmd, let field = gallery.filterField {
            switch key {
            case .delete: field.deleteBackward(); return true
            case .space: field.focus(); field.append(" "); return true
            case .other where !chars.isEmpty && chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }):
                field.focus()
                field.append(chars)
                return true
            default: break
            }
        }
        let count = layout.count
        switch key {
        case .left: selectCell(max(0, gallery.selected - 1))
        case .right: selectCell(min(count - 1, gallery.selected + 1))
        case .up: if let n = layout.neighbour(of: gallery.selected, up: true) { selectCell(n) }
        case .down: if let n = layout.neighbour(of: gallery.selected, up: false) { selectCell(n) }
        case .pageUp, .pageDown: pageGallery(down: key == .pageDown)
        case .home: selectCell(0)
        case .end: selectCell(count - 1)
        case .enter: closeGallery(opening: gallery.selected)
        case .space: closeGallery(opening: gallery.selected)
        default:
            if cmd && (shortcut == "+" || shortcut == "=") { changeColumns(by: -1); return true }
            if cmd && shortcut == "-" { changeColumns(by: 1); return true }
            if cmd { return false }
            // Letter keys are always commands, as in the viewer (docs/UI_SPEC.md §8): names are found with the filter
            // (/ or ⌘F), whose field takes the letters while it is shown. There used to be type-to-select as well,
            // which needed a 1 s rule to tell a name being typed from G, F, Q, + and −.
            if let command = KeyBindings.command(key: .other, characters: shortcut, modifiers: [], context: keyContext),
               [.zoomIn, .zoomOut, .toggleFullScreen, .toggleGallery, .toggleInfo, .showShortcuts, .quit, .filter].contains(command) {
                perform(command)
            }
        }
        return true
    }

    func selectCell(_ i: Int) {
        guard let layout = gallery.layout, layout.count > 0 else { return }
        gallery.selected = min(max(i, 0), layout.count - 1)
        gallery.scroll = layout.scrollToReveal(gallery.selected, scroll: gallery.scroll, height: galleryViewSize.height,
                                               topInset: galleryTopInset)
        updateGalleryHeader()
        requestGalleryThumbnails()
        metalView.setNeedsRender()
    }

    private func pageGallery(down: Bool) {
        guard let layout = gallery.layout, layout.count > 0 else { return }
        let h = galleryViewSize.height - galleryTopInset
        gallery.scroll = layout.clampScroll(gallery.scroll + (down ? h : -h), height: galleryViewSize.height)
        let f = layout.frames[gallery.selected]
        let probe = CGPoint(x: f.midX, y: gallery.scroll + galleryViewSize.height / 2)
        let candidates = layout.visible(y0: gallery.scroll, y1: gallery.scroll + galleryViewSize.height)
        if let nearest = candidates.min(by: { hypot(layout.frames[$0].midX - probe.x, layout.frames[$0].midY - probe.y)
                                              < hypot(layout.frames[$1].midX - probe.x, layout.frames[$1].midY - probe.y) }) {
            gallery.selected = nearest
        }
        updateGalleryHeader()
        requestGalleryThumbnails()
        metalView.setNeedsRender()
    }

    /// More columns (smaller cells) or fewer (bigger cells), within the Settings range.
    func changeColumns(by delta: Int) {
        let range = Settings.galleryColumnsRange
        let columns = min(max(settings.galleryColumns + delta, range.lowerBound), range.upperBound)
        guard columns != settings.galleryColumns else { return }
        settings.galleryColumns = columns
        rebuildGalleryLayout(keepAnchor: gallery.selected)
    }

    func galleryPoint(_ event: NSEvent) -> CGPoint {
        let p = content.convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: content.bounds.height - p.y + gallery.scroll)
    }

    /// Remembers the cell under the pointer (kept still when sizes arrive); nothing is drawn for it: the selection
    /// ring is the only mark in the grid (docs/UI_SPEC.md §8).
    func galleryMouseMoved(_ event: NSEvent) {
        gallery.hovered = gallery.layout?.index(at: galleryPoint(event))
    }

    func galleryMouseUp(_ event: NSEvent) {
        guard gallery.animation == nil, let i = gallery.layout?.index(at: galleryPoint(event)) else { return }
        gallery.selected = i
        closeGallery(opening: i)
    }

    func galleryScroll(_ event: NSEvent) {
        guard let layout = gallery.layout else { return }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 40
        gallery.scroll = layout.clampScroll(gallery.scroll - dy, height: galleryViewSize.height)
        galleryMouseMoved(event)
        requestGalleryThumbnails()
        metalView.setNeedsRender()
    }

    /// Pinch changes the column count one step at a time; pinching out past the fewest columns opens the cell
    /// under the fingers.
    func galleryMagnify(_ event: NSEvent) {
        if event.phase == .began { gallery.pinchAccumulated = 0 }
        gallery.pinchAccumulated += event.magnification
        let fewest = settings.galleryColumns <= Settings.galleryColumnsRange.lowerBound
        if fewest && gallery.pinchAccumulated > 0.4, let i = gallery.layout?.index(at: galleryPoint(event)) {
            gallery.pinchAccumulated = 0
            closeGallery(opening: i)
            return
        }
        if gallery.pinchAccumulated >= Tuning.galleryPinchStep && !fewest {
            gallery.pinchAccumulated = 0
            changeColumns(by: -1)
        } else if gallery.pinchAccumulated <= -Tuning.galleryPinchStep {
            gallery.pinchAccumulated = 0
            changeColumns(by: 1)
        }
    }

    func galleryResized() {
        guard gallery.isOpen else { return }
        rebuildGalleryLayout(keepAnchor: gallery.selected)
        layoutGalleryHeader()
    }

    // MARK: Header

    private func showGalleryHeader(_ show: Bool) {
        if show && gallery.header == nil {
            let header = GalleryHeader(frame: .zero)
            header.onSize = { [weak self] bigger in self?.changeColumns(by: bigger ? -1 : 1) }
            header.onFilter = { [weak self] in self?.perform(.filter) }
            content.addSubview(header)
            gallery.header = header
        }
        gallery.header?.isHidden = !show
        layoutGalleryHeader()
    }

    private func layoutGalleryHeader() {
        let b = content.bounds
        gallery.header?.frame = CGRect(x: 0, y: b.height - galleryHeaderHeight, width: b.width, height: galleryHeaderHeight)
        // The field floats in the middle of the row kept for it under the bar.
        let width = min(GalleryFilterField.maxWidth, b.width - 32)
        let y = b.height - galleryHeaderHeight - (GalleryFilterField.rowHeight + GalleryFilterField.height) / 2
        gallery.filterField?.frame = CGRect(x: ((b.width - width) / 2).rounded(), y: y.rounded(), width: width, height: GalleryFilterField.height)
        gallery.emptyView?.frame = CGRect(x: 0, y: 0, width: b.width, height: max(0, b.height - galleryTopInset))
    }

    func updateGalleryHeader() {
        guard gallery.isOpen else { return }
        let folder = (nav.folder?.path as NSString?)?.abbreviatingWithTildeInPath ?? ""
        let name = gallery.entries.indices.contains(gallery.selected) ? gallery.entries[gallery.selected].name : ""
        let count = String(localized: "gallery.imageCount", defaultValue: "\(nav.all.count) images")
        gallery.header?.text = ([folder, count] + (name.isEmpty ? [] : [name])).joined(separator: " · ")
    }

    // MARK: Filter

    /// Shows or hides the filter field over the grid; the grid moves down to make room for it.
    func showFilterField(_ show: Bool, focus: Bool = false, rebuild: Bool = true) {
        if show && gallery.filterField == nil {
            let field = GalleryFilterField(frame: .zero)
            field.onChange = { [weak self] text in self?.setGalleryFilter(text) }
            field.onKey = { [weak self] key in _ = self?.galleryKey(key, characters: "", modifiers: []) }
            content.addSubview(field)
            gallery.filterField = field
        }
        let changed = gallery.filterShown != show
        gallery.filterShown = show
        gallery.filterField?.isHidden = !show
        if show, gallery.filterField?.text != gallery.filterText { gallery.filterField?.text = gallery.filterText }
        layoutGalleryHeader()
        if changed && rebuild { rebuildGalleryLayout(keepAnchor: gallery.selected) }
        if show && focus { gallery.filterField?.focus() }
        if !show { window.makeFirstResponder(content) }
        updateGalleryFilterInfo()
    }

    /// The grid shows the files matching `text`; the selected image stays selected while it matches, else the
    /// image the gallery came from, else the first match.
    func setGalleryFilter(_ text: String) {
        guard gallery.isOpen else { return }
        gallery.filterText = text
        if let field = gallery.filterField, field.text != text { field.text = text }
        let keep = [gallery.entries.indices.contains(gallery.selected) ? gallery.entries[gallery.selected].url : nil, gallery.openedFromURL]
        gallery.entries = NameFilter(text).apply(nav.all)
        let kept = keep.lazy.compactMap { url in url.flatMap { u in self.gallery.entries.firstIndex { $0.url == u } } }.first
        gallery.selected = kept ?? 0
        gallery.hovered = nil
        if kept == nil { gallery.scroll = 0 }
        rebuildGalleryLayout()
        if let layout = gallery.layout, layout.count > 0 {
            gallery.scroll = layout.scrollToReveal(gallery.selected, scroll: gallery.scroll, height: galleryViewSize.height,
                                                   topInset: galleryTopInset)
        }
        updateGalleryHeader()
        updateGalleryFilterInfo()
        requestGalleryThumbnails()
        metalView.setNeedsRender()
    }

    /// Match count in the field, and the message over an empty grid.
    func updateGalleryFilterInfo() {
        let filtering = gallery.isOpen && NameFilter(gallery.filterText).isActive
        gallery.filterField?.count = filtering ? "\(gallery.entries.count)/\(nav.all.count)" : ""
        let empty = filtering && gallery.entries.isEmpty
        if empty && gallery.emptyView == nil {
            let view = MessageView(frame: .zero)
            content.addSubview(view, positioned: .above, relativeTo: metalView)
            gallery.emptyView = view
        }
        gallery.emptyView?.onLightBackground = settings.backgroundIsLight
        gallery.emptyView?.message = empty ? String(localized: "gallery.filter.noMatch", defaultValue: "No images match “\(gallery.filterText)”") : ""
        layoutGalleryHeader()
    }
}

/// Top bar of the gallery: folder, count, focused file name, and cell size buttons.
@MainActor
final class GalleryHeader: NSView {
    private let label = NSTextField(labelWithString: "")
    var onSize: ((Bool) -> Void)?
    var onFilter: (() -> Void)?

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Same type and layout as the viewer's title bar (TitleBarOverlay): centered title, buttons on the right.
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = NSColor(white: 1, alpha: 0.92)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        // Circled symbols at the title bar buttons' size: a bare "−" was too small to aim at.
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        func symbol(_ name: String) -> NSImage {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) ?? NSImage()
        }
        let smaller = NSButton(image: symbol("minus.circle"), target: self, action: #selector(smallerPressed))
        let bigger = NSButton(image: symbol("plus.circle"), target: self, action: #selector(biggerPressed))
        for b in [smaller, bigger] {
            b.isBordered = false
            b.contentTintColor = NSColor(white: 1, alpha: 0.85)
            b.toolTip = String(localized: "gallery.cellSizeHelp", defaultValue: "Cell size (⌘− / ⌘+, pinch)")
            b.widthAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let filter = NSButton(image: symbol("magnifyingglass.circle"), target: self, action: #selector(filterPressed))
        filter.isBordered = false
        filter.contentTintColor = NSColor(white: 1, alpha: 0.85)
        filter.toolTip = String(localized: "gallery.filterHelp", defaultValue: "Filter by name (/ or ⌘F)")
        filter.widthAnchor.constraint(equalToConstant: 24).isActive = true
        let buttons = NSStackView(views: [filter, smaller, bigger])
        buttons.spacing = 4
        buttons.translatesAutoresizingMaskIntoConstraints = false
        let holder = TextShadowHolder()
        holder.addSubview(label)
        holder.addSubview(buttons)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: holder.leadingAnchor, constant: 96),
            label.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8),
            buttons.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -8),
            buttons.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])
        let background = OverlayBackground.make(content: holder)
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func smallerPressed() { onSize?(false) }
    @objc private func biggerPressed() { onSize?(true) }
    @objc private func filterPressed() { onFilter?() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}
