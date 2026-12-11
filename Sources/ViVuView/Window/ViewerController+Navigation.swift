import AppKit
import ViVuCore
import ViVuRender

/// Decoded state of one image in the neighbourhood of the current one (docs/TECH_SPEC.md §5.2).
@MainActor
final class ImageSlot {
    let url: URL
    var meta: ImageMeta?
    /// Stage 0: small thumbnail (ThumbnailCache, M5).
    var thumb: DecodedTexture?
    /// Stage 1: sharp at screen size.
    var screen: DecodedTexture?
    var error: String?
    /// Huge TIFF/PSB: the reader to zoom with, kept only for the current image and the next one.
    var source: RegionSource?
    var ticket: DecodeTicket?
    var lane: DecodeScheduler.Lane?

    init(url: URL) { self.url = url }

    var best: DecodedTexture? { screen ?? thumb }
    var isDone: Bool { screen != nil || error != nil }
    var bytes: Int { (screen?.texture.estimatedBytes ?? 0) + (thumb?.texture.estimatedBytes ?? 0) }
}

/// Folder, position and the decoded neighbours.
@MainActor
final class NavigationState {
    var folder: URL?
    /// Every image file of the folder, sorted.
    var all: [FolderEntry] = []
    /// What the viewer browses: `all` with the filter applied (docs/UI_SPEC.md §8). `index` points into this list.
    var entries: [FolderEntry] = []
    var filter = NameFilter.none
    var index: Int?
    /// Last browsing direction, +1 or −1.
    var direction = 1
    var slots: [URL: ImageSlot] = [:]
    var watcher: FolderWatcher?
    /// The order `all` is in, and whether it is Finder's (scripts).
    var order: FolderOrder?
    var orderFromFinder = false
    var scanTicket: DecodeTicket?
    var scanning = false
    /// Steps requested while the folder was still being scanned.
    var pendingSteps = 0
    /// Delayed request for the thumbnails around the current image.
    var thumbTask: Task<Void, Never>?
    /// The slot whose pixels are on screen (may lag behind `index` until it decodes).
    var shownURL: URL?
    /// URLs of this folder's files that came from outside (`open`: Finder, drop, ⌘O), as given. Scans keep them
    /// (`FolderIndex.keepingURLs`), so every URL in the list, the slots and the thumbnails stays the same one.
    var openedURLs: [URL] = []

    var currentURL: URL? { index.flatMap { entries.indices.contains($0) ? entries[$0].url : nil } }
}

extension ViewerController {
    // MARK: Opening

    /// Opens a file: shows it at once, then scans its folder in the background.
    func open(_ url: URL) {
        // Keep the URL as given (no standardizing: it turns /private/tmp into /tmp and breaks matching
        // against the folder scan, whose URLs are built from the same folder URL).
        let url = url.absoluteURL
        let folder = url.deletingLastPathComponent()
        // A file opened while the gallery is up (drop, Finder, ⌘O) is shown in the viewer.
        dismissGalleryNow()
        // Opening a file shows its whole folder again (docs/UI_SPEC.md §8).
        if nav.filter.isActive {
            nav.filter = .none
            nav.entries = nav.all
            updateFilterChip()
            folderChanged()
        }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        centerOnNextResize = true
        // Nothing on screen yet: the empty window's hint ("Drop an image here…") goes while the file loads.
        if texture == nil && lastError == nil { messageView.message = "" }
        if folder != nav.folder {
            nav.folder = folder
            nav.slots.values.forEach { $0.ticket?.cancel() }
            nav.slots = [:]
            nav.entries = [FolderEntry(url: url, fileSize: 0, modified: .distantPast, created: .distantPast)]
            nav.all = nav.entries
            nav.index = 0
            nav.openedURLs = [url]
            nav.watcher = FolderWatcher(folder: folder) { [weak self] in self?.rescanFolder() }
            scanFolder(keeping: url)
        } else if let i = nav.entries.firstIndex(where: { $0.url.path == url.path }) {
            nav.index = i
        } else {
            nav.entries.append(FolderEntry(url: url, fileSize: 0, modified: .distantPast, created: .distantPast))
            nav.all = nav.entries
            nav.index = nav.entries.count - 1
            nav.openedURLs.append(url)
            scanFolder(keeping: url)
        }
        nav.direction = 1
        currentChanged()
    }

    private func scanFolder(keeping url: URL) {
        guard let folder = nav.folder else { return }
        nav.scanTicket?.cancel()
        nav.scanning = true
        let own = appOrder
        let followFinder = settings.sortFollowsFinder
        let asked = nav.currentURL ?? url
        // A Finder URL may spell "Bảng.png" in another Unicode form than the scan: the file keeps the URL it was opened
        // with, or the decode keyed by it would never land (docs/TECH_SPEC.md §5.1).
        let opened = nav.openedURLs
        nav.scanTicket = scheduler.submit(.background, priority: .veryHigh, work: { _ in
            let finder = followFinder ? FinderOrder.order(for: folder) : nil
            let order = finder ?? own
            let entries = FolderIndex.keepingURLs(opened, in: try FolderIndex.scan(folder, order: order))
            // A file opened by hand may not be one the scan lists (unknown extension): it stays while it exists.
            let listed = entries.contains { $0.url.path == asked.path }
            return (entries, listed || FileManager.default.fileExists(atPath: asked.path), order, finder != nil)
        }, completion: { [weak self] result in
            guard let self, nav.folder == folder else { return }
            nav.scanning = false
            guard case .success(let scanned) = result else { return }
            nav.order = scanned.2
            nav.orderFromFinder = scanned.3
            var all = scanned.0
            let keep = nav.currentURL ?? url
            if !all.contains(where: { $0.url.path == keep.path }), keep.path == asked.path, scanned.1 {
                all.append(FolderEntry(url: keep, fileSize: 0, modified: .distantPast, created: .distantPast))
            }
            guard !all.isEmpty else { folderBecameEmpty(); return }
            // SVGs here: WebKit starts now rather than on the first one shown (docs/TECH_SPEC.md §4.5).
            if all.contains(where: { VectorImage.isVector($0.url) }) { WebSVGRenderer.prewarm() }
            // The filter stays while files come and go; when no file matches it any more, it goes.
            var entries = nav.filter.apply(all)
            if entries.isEmpty {
                nav.filter = .none
                entries = all
                updateFilterChip()
            }
            let found = entries.firstIndex { $0.url.path == keep.path }
            nav.all = all
            nav.entries = entries
            nav.index = found ?? min(nav.index ?? 0, entries.count - 1)
            // Filmstrip and gallery first: they index `nav.entries` and must not draw with the old list.
            folderChanged()
            // The file being viewed was deleted or renamed: its neighbour takes its place (docs/TECH_SPEC.md §10).
            if found == nil { currentChanged() }
            if nav.pendingSteps != 0 {
                let steps = nav.pendingSteps
                nav.pendingSteps = 0
                step(by: steps)
            } else if found != nil {
                refreshPreload()
                updateStatus()
            }
        })
    }

    /// The last image of the folder is gone (trash, or deleted from outside): back to the empty window.
    func folderBecameEmpty() {
        dismissGalleryNow()
        finishTransitionNow()
        nav.slots.values.forEach { $0.ticket?.cancel() }
        nav.slots = [:]
        nav.entries = []
        nav.all = []
        nav.filter = .none
        updateFilterChip()
        nav.index = nil
        nav.shownURL = nil
        nav.pendingSteps = 0
        nav.thumbTask?.cancel()
        animation.reset()
        detail.reset()
        infoTicket?.cancel()
        info = nil
        currentURL = nil
        texture = nil
        meta = nil
        lastError = nil
        window.representedURL = nil
        titleBar.title = ""
        updateWindowTitle()
        messageView.message = String(localized: "viewer.folderEmpty", defaultValue: "No images left in this folder")
        metalView.setNeedsRender()
        finishLoad()
        updateStatusVisibility()
        folderChanged()
    }

    /// The folder changed on disk: rescan, staying on the same file (or its neighbour if it is gone).
    func rescanFolder() {
        guard let url = nav.currentURL else { return }
        scanFolder(keeping: url)
    }

    /// The order from the Sort settings, used when Finder's is off or gives none.
    var appOrder: FolderOrder {
        FolderOrder(key: FolderSort(rawValue: settings.sortKey.rawValue) ?? .name, ascending: settings.sortAscending)
    }

    /// Back from another app (often Finder, where the folder's sort may have changed): rescans only when the order
    /// to use is no longer the one the list is in.
    func recheckFinderOrder() {
        guard settings.sortFollowsFinder, let folder = nav.folder, !nav.scanning, let current = nav.order else { return }
        let own = appOrder
        Task.detached(priority: .utility) {
            let order = FinderOrder.order(for: folder) ?? own
            await MainActor.run { [weak self] in
                guard let self, self.nav.folder == folder, !self.nav.scanning, self.nav.order == current, order != current else { return }
                self.rescanFolder()
            }
        }
    }

    /// The file list changed: filmstrip and gallery follow.
    func folderChanged() {
        filmstripFolderChanged()
        galleryFolderChanged()
    }

    // MARK: Moving

    func step(by delta: Int) {
        guard let index = nav.index else { return }
        if nav.scanning {
            nav.pendingSteps += delta
            return
        }
        let count = nav.entries.count
        var target = index + delta
        if settings.wrapAround {
            target = ((target % count) + count) % count
        } else if !(0..<count).contains(target) {
            bounceAtEnd(direction: delta > 0 ? 1 : -1)
            return
        }
        go(to: target, direction: delta > 0 ? 1 : -1)
    }

    func go(to target: Int, direction: Int) {
        guard nav.entries.indices.contains(target), target != nav.index else { return }
        nav.index = target
        nav.direction = direction
        currentChanged()
    }

    /// The current index changed: show the best pixels we have, then plan decodes.
    func currentChanged() {
        guard let url = nav.currentURL else { return }
        let signpost = Signposts.navigate.beginInterval("Navigate", id: Signposts.navigate.makeSignpostID(), "\(url.lastPathComponent)")
        defer { Signposts.navigate.endInterval("Navigate", signpost) }
        currentURL = url
        if animation.url != nil && animation.url != url { animation.reset() }
        info = nil
        infoTicket?.cancel()
        updateWindowTitle()
        window.representedURL = url
        titleBar.title = url.lastPathComponent
        let slot = slot(for: url)
        if slot.screen == nil, slot.thumb == nil, let thumb = thumbs.texture(for: url) { slot.thumb = thumb }   // stage 0
        isLoading = !slot.isDone
        // A new wait: the spinner's delay starts again (docs/UI_SPEC.md §11).
        updateLoadingSpinner(restart: true)
        if let best = slot.best {
            nav.shownURL = url
            showDecoded(best, url: url, isNewImage: true)
        } else if let error = slot.error {
            nav.shownURL = url
            showError(error, url: url)
        }
        // else: keep the previous picture while this one decodes (docs/UI_SPEC.md §11).
        refreshPreload()
        readInfo(url)
        updateStatus()
        if slot.isDone { finishLoad() }
        imageWillAppear(url)
    }

    func imageWillAppear(_ url: URL) {
        filmstripCurrentChanged()
        detailImageChanged(url)
    }

    private func readInfo(_ url: URL) {
        infoTicket = scheduler.submit(.background, priority: .high, work: { _ in try ImageInfo.read(url) },
                                      completion: { [weak self] result in
            guard let self, currentURL == url else { return }
            info = try? result.get()
            updateStatus()
        })
    }

    func slot(for url: URL) -> ImageSlot {
        if let slot = nav.slots[url] { return slot }
        let slot = ImageSlot(url: url)
        nav.slots[url] = slot
        return slot
    }

    // MARK: Preloading

    /// Keeps the planned neighbours decoded and drops everything else (docs/TECH_SPEC.md §5.2–5.3).
    func refreshPreload() {
        guard let index = nav.index, !nav.entries.isEmpty else { return }
        // Under memory pressure: fewer neighbours.
        let perSide = memoryWatcherLevelLimit ?? settings.preloadEachSide
        let plan = PreloadPlanner.plan(index: index, count: nav.entries.count, direction: nav.direction,
                                       perSide: perSide, wrap: settings.wrapAround)
        let wanted = plan.screen.map { nav.entries[$0].url }
        // Thumbnails around the current image (stage 0) wait until browsing pauses (Tuning).
        let thumbURLs = plan.thumbnails.map { nav.entries[$0].url }
        nav.thumbTask?.cancel()
        nav.thumbTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Tuning.navigationThumbnailDelay))
            guard let self, !Task.isCancelled else { return }
            thumbs.want(thumbURLs, client: "navigation")
        }
        let wantedSet = Set(wanted)
        // Drop slots that left the neighbourhood (keep the one still on screen).
        for (url, slot) in nav.slots where !wantedSet.contains(url) && url != nav.shownURL {
            slot.ticket?.cancel()
            nav.slots[url] = nil
        }
        // Region sources of huge files hold hundreds of MB: keep them for the current image and the next only.
        for (rank, url) in wanted.enumerated() where rank > 1 { nav.slots[url]?.source = nil }
        for (rank, url) in wanted.enumerated() {
            let slot = slot(for: url)
            if slot.isDone { continue }
            let isCurrent = rank == 0
            let lane: DecodeScheduler.Lane = isCurrent ? .interactive : .background
            if let ticket = slot.ticket, !ticket.isCancelled {
                // Promote a neighbour that became current and has not started yet.
                if isCurrent && slot.lane == .background && !ticket.isExecuting {
                    ticket.cancel()
                } else {
                    continue
                }
            }
            decode(slot, lane: lane, rank: rank)
        }
    }

    private func decode(_ slot: ImageSlot, lane: DecodeScheduler.Lane, rank: Int) {
        let url = slot.url
        let renderer = renderer
        let longSide = screenLongSide
        let preferEmbedded = settings.rawMode == .embeddedPreview
        let priority: DecodeScheduler.Priority = switch rank {
        case 0: .veryHigh
        case 1: .high
        case 2, 3: .normal
        default: .low
        }
        slot.lane = lane
        slot.ticket = scheduler.submit(lane, priority: priority, work: { isCancelled in
            let state = Signposts.decode.beginInterval("Decode", id: Signposts.decode.makeSignpostID(), "\(url.lastPathComponent)")
            defer { Signposts.decode.endInterval("Decode", state) }
            let (pixels, meta, source) = try SourceFactory.screenDecode(url, screenLongSide: longSide,
                                                                         preferEmbedded: preferEmbedded, isCancelled: isCancelled)
            if isCancelled() { throw DecodeError.cancelled }
            let texture = try renderer.makeTexture(pixels)
            return (DecodedTexture(texture: texture, meta: meta,
                                   coverage: Double(pixels.width) / Double(max(1, meta.orientedSize.width))),
                    source.map(SourceBox.init))
        }, completion: { [weak self] result in
            guard let self, nav.slots[url] === slot else { return }
            slot.ticket = nil
            switch result {
            case .success(let (decoded, box)):
                slot.screen = decoded
                slot.meta = decoded.meta
                slot.source = box?.source
            case .failure(DecodeError.cancelled):
                return
            case .failure(let error):
                slot.error = "\(error)"
            }
            slotFinished(slot)
        })
    }

    private func slotFinished(_ slot: ImageSlot) {
        guard slot.url == nav.currentURL else { return }
        let isNew = nav.shownURL != slot.url
        nav.shownURL = slot.url
        if let screen = slot.screen {
            showDecoded(screen, url: slot.url, isNewImage: isNew)
        } else if let error = slot.error {
            showError(error, url: slot.url)
        }
        finishLoad()
        updateDetail()
        // Neighbours waited while a huge image decoded; let them go now.
        refreshPreload()
    }

    // MARK: Trash

    func moveCurrentToTrash() {
        guard let url = nav.currentURL else { return }
        if settings.confirmTrash {
            let alert = NSAlert()
            alert.messageText = String(localized: "trash.confirm.title", defaultValue: "Move \"\(url.lastPathComponent)\" to the Trash?")
            alert.addButton(withTitle: String(localized: "trash.confirm.move", defaultValue: "Move to Trash"))
            alert.addButton(withTitle: String(localized: "trash.confirm.cancel", defaultValue: "Cancel"))
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = String(localized: "trash.confirm.dontAsk", defaultValue: "Don't ask again")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { settings.confirmTrash = false }
        }
        // Off the main thread: on a network volume the move can take seconds.
        scheduler.submit(.interactive, priority: .veryHigh, work: { _ in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result {
                NSAlert(error: error).runModal()
                return
            }
            removeTrashed(url)
        })
    }

    private func removeTrashed(_ url: URL) {
        nav.slots[url]?.ticket?.cancel()
        nav.slots[url] = nil
        // The folder watcher may have rescanned already; then the entry is gone and there is nothing to do.
        let allIndex = nav.all.firstIndex { $0.url == url }
        nav.all.removeAll { $0.url == url }
        guard let index = nav.entries.firstIndex(where: { $0.url == url }) else { return }
        let wasCurrent = index == nav.index
        nav.entries.remove(at: index)
        if nav.all.isEmpty { folderBecameEmpty(); return }
        if nav.entries.isEmpty {
            // The last match went to the Trash: the whole folder again, at the same place in it.
            nav.filter = .none
            nav.entries = nav.all
            nav.index = min(allIndex ?? 0, nav.all.count - 1)
            updateFilterChip()
            folderChanged()
            currentChanged()
            return
        }
        if wasCurrent {
            nav.index = min(index, nav.entries.count - 1)
            folderChanged()
            currentChanged()
        } else {
            if let i = nav.index, i > index { nav.index = i - 1 }
            folderChanged()
            refreshPreload()
            updateStatus()
        }
    }
}
