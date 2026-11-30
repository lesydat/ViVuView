import AppKit
import os
import ViVuCore
import ViVuRender

/// Tiles of a zoomed-in SVG (docs/TECH_SPEC.md §4.5): drawn at screen resolution while the view moves, the way a
/// browser keeps a page sharp while it scrolls. Wanted tiles are worked out again on every viewport change (no
/// waiting for the motion to stop: trackpad momentum kept a timer from firing for a second or more), and pulled a
/// couple at a time, so the queue never fills with tiles the view has already left.
@MainActor
final class VectorTileState {
    enum Engine { case webKit, coreSVG }

    var grid: VectorTileGrid?
    var engine: Engine?
    /// The image the grid is (being) made for.
    var gridURL: URL?
    var gridTicket: DecodeTicket?
    var gridTask: Task<Void, Never>?
    /// WebKit could not lay the document out: the whole-document drawing stays.
    var unavailable = false
    /// Zoomed in past the whole-document drawing.
    var active = false
    var level = 0
    var wanted: [TileKey] = []
    var wantedSet: Set<TileKey> = []
    /// WebKit snapshots asked for (with when), their copies into textures, CoreSVG drawings.
    var snapshotting: [TileKey: CFTimeInterval] = [:]
    var copying: [TileKey: DecodeTicket] = [:]
    var coreTickets: [TileKey: DecodeTicket] = [:]
    var failed: Set<TileKey> = []
    var motion = PanMotion()
    /// The trackpad events now arriving come after the finger lifted.
    var momentum = false
    var lastEvent: CFTimeInterval = 0
    /// Bumped on every reset: results of older work are dropped.
    var generation = 0
    // Counters for --bench-pan.
    var started = 0, skipped = 0, failedCount = 0
    var drawMs: [Double] = [], snapMs: [Double] = []
    /// Copy and texture upload times of WebKit tiles (filled off the main thread).
    let copyTimes = OSAllocatedUnfairLock<[(place: Double, texture: Double)]>(initialState: [])

    var inFlight: Int { snapshotting.count + coreTickets.count }
    var isBusy: Bool { !snapshotting.isEmpty || !copying.isEmpty || !coreTickets.isEmpty }

    func reset() {
        copying.values.forEach { $0.cancel() }
        coreTickets.values.forEach { $0.cancel() }
        gridTicket?.cancel()
        gridTask?.cancel()
        generation += 1
        grid = nil
        engine = nil
        gridURL = nil
        gridTicket = nil
        gridTask = nil
        unavailable = false
        active = false
        wanted = []
        wantedSet = []
        snapshotting = [:]
        copying = [:]
        coreTickets = [:]
        failed = []
        motion = PanMotion()
        momentum = false
    }
}

extension ViewerController {
    /// Zoomed in past the whole-document drawing: tiles for what is on screen.
    func updateVectorTiles(_ url: URL, meta: ImageMeta) {
        detail.vector.active = true
        ensureVectorGrid(url, meta: meta)
        planVectorTiles(sampleMotion: true)
    }

    /// Back within the whole-document drawing: nothing more is drawn; drawn tiles stay for zooming in again.
    func stopVectorTiles() {
        let vector = detail.vector
        vector.active = false
        vector.wanted = []
        vector.wantedSet = []
        for (key, ticket) in vector.coreTickets where !ticket.isExecuting {
            ticket.cancel()
            vector.coreTickets[key] = nil
        }
    }

    /// The grid comes from the renderer's page: WebKit's laid-out page (asked once per image), or for CoreSVG a page
    /// of the document's shape. Which renderer draws the file is read off the main thread (it scans the file).
    private func ensureVectorGrid(_ url: URL, meta: ImageMeta) {
        let vector = detail.vector
        guard vector.gridURL != url, !vector.unavailable else { return }
        vector.gridURL = url
        let generation = vector.generation
        let doc = meta.orientedSize
        let version = meta.modificationDate
        vector.gridTicket = scheduler.submit(.interactive, priority: .high, work: { _ in
            WebSVGRenderer.needsWebKit(url)
        }, completion: { [weak self] result in
            guard let self, detail.url == url, detail.vector.generation == generation else { return }
            detail.vector.gridTicket = nil
            if (try? result.get()) == true {
                detail.vector.gridTask = Task { @MainActor [weak self] in
                    let page = try? await WebSVGRenderer.pageSize(url, version: version)
                    guard let self, detail.url == url, detail.vector.generation == generation else { return }
                    guard let page else { detail.vector.unavailable = true; return }
                    setVectorGrid(VectorTileGrid(page: page, doc: doc, tileSide: Tuning.vectorTileSide), engine: .webKit)
                }
            } else {
                setVectorGrid(VectorTileGrid(page: VectorTileGrid.syntheticPage(doc: doc), doc: doc, tileSide: Tuning.vectorTileSideCoreSVG),
                              engine: .coreSVG)
            }
        })
    }

    private func setVectorGrid(_ grid: VectorTileGrid, engine: VectorTileState.Engine) {
        detail.vector.grid = grid
        detail.vector.engine = engine
        planVectorTiles(sampleMotion: false)
    }

    /// Works out the wanted tiles for the current view (and where it is heading) and starts drawing the first ones.
    /// `sampleMotion`: called for a viewport change (pan, zoom), not for a tile arriving.
    func planVectorTiles(sampleMotion: Bool) {
        let vector = detail.vector
        guard vector.active, let grid = vector.grid, let meta else { return }
        let vp = effectiveViewport
        let now = CACurrentMediaTime()
        if sampleMotion {
            vector.lastEvent = now
            vector.motion.momentum = vector.momentum
            vector.motion.sample(center: vp.center, scale: vp.scale, time: now)
        }
        let level = grid.level(scale: vp.scale)
        vector.level = level
        let visible = grid.visible(TilePlanner.visibleRect(viewport: vp, view: viewSize, imageSize: meta.orientedSize))
        let leadDoc = vector.motion.lead(at: now, cap: CGSize(width: viewSize.width / vp.scale, height: viewSize.height / vp.scale))
        let middle = vp.imagePoint(CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), view: viewSize)
        let tiles = detail.tiles
        let wanted = VectorTilePlan.wanted(grid: grid, level: level, visible: visible,
                                           lead: CGVector(dx: leadDoc.dx * grid.kx, dy: leadDoc.dy * grid.ky),
                                           center: CGPoint(x: middle.x * grid.kx, y: middle.y * grid.ky),
                                           isCached: { tiles.contains($0) }, failed: vector.failed,
                                           capacity: grid.capacity(budgetBytes: tiles.budget), coarsest: coarsestVectorLevel(grid))
        vector.wanted = wanted
        vector.wantedSet = Set(wanted)
        // Wanted tiles are the recently used ones: the cache evicts the others first.
        for key in wanted where detail.tiles.contains(key) { _ = detail.tiles.get(key) }
        for (key, ticket) in vector.coreTickets where !vector.wantedSet.contains(key) && !ticket.isExecuting {
            ticket.cancel()
            vector.coreTickets[key] = nil
        }
        pumpVectorTiles()
    }

    /// Tiles coarser than this are no sharper than the whole-document drawing under them.
    private func coarsestVectorLevel(_ grid: VectorTileGrid) -> Int {
        guard let texture else { return grid.maxLevel }
        return grid.coarsestSharperThan(baseLongSide: max(texture.texture.width, texture.texture.height))
    }

    /// Starts wanted tiles, best first, until `Tuning.vectorTilesInFlight` are being drawn.
    private func pumpVectorTiles() {
        let vector = detail.vector
        while vector.inFlight < Tuning.vectorTilesInFlight,
              let next = vector.wanted.first(where: { key in
                  !detail.tiles.contains(key) && vector.snapshotting[key] == nil && vector.copying[key] == nil
                      && vector.coreTickets[key] == nil && !vector.failed.contains(key)
              }) {
            startVectorTile(next)
        }
    }

    private func startVectorTile(_ key: TileKey) {
        let vector = detail.vector
        guard let grid = vector.grid, let engine = vector.engine, let url = detail.url else { return }
        let (read, paddedUV) = grid.padded(key)
        let out = grid.outSize(read, level: key.level)
        let generation = vector.generation
        let start = CACurrentMediaTime()
        let renderer = renderer
        vector.started += 1
        switch engine {
        case .coreSVG:
            let unit = grid.unitRect(read)
            vector.coreTickets[key] = scheduler.submit(.interactive, priority: .high, work: { isCancelled in
                if isCancelled() { throw DecodeError.cancelled }
                let pixels = try VectorImage.renderRegion(url, region: unit, size: out)
                if isCancelled() { throw DecodeError.cancelled }
                // CoreSVG stretches the read rect over the whole drawing: the tile lies where it lies in the read.
                return TileTexture(texture: try renderer.makeTexture(pixels, mipmapped: true), uv: paddedUV)
            }, completion: { [weak self] result in
                self?.vectorTileArrived(key, generation: generation, start: start, result: result)
            })
        case .webKit:
            vector.snapshotting[key] = start
            let version = meta?.modificationDate
            // WebKit draws every tile of a level at the same scale: the drawing's last column may be part empty.
            let uv = grid.uv(key, read: read, out: out)
            Task { @MainActor [weak self] in
                do {
                    let shot = try await WebSVGRenderer.tile(url, version: version, pageRect: grid.pageRect(read),
                                                             scale: grid.outputPerPage(level: key.level),
                                                             expectedPage: grid.page, stillWanted: { [weak self] in
                        guard let self else { return false }
                        return detail.vector.generation == generation && detail.vector.wantedSet.contains(key)
                    })
                    guard let self, detail.vector.generation == generation, detail.vector.snapshotting[key] == start else { return }
                    detail.vector.snapshotting[key] = nil
                    detail.vector.snapMs.append((CACurrentMediaTime() - start) * 1000)
                    let copyTimes = detail.vector.copyTimes
                    // The page is free for the next tile while this one is copied off the main thread.
                    detail.vector.copying[key] = scheduler.submit(.interactive, priority: .veryHigh, work: { _ in
                        let c0 = CACurrentMediaTime()
                        let px = try WebSVGRenderer.place(shot, out)
                        let c1 = CACurrentMediaTime()
                        let tex = try renderer.makeTexture(px, mipmapped: true)
                        let c2 = CACurrentMediaTime()
                        copyTimes.withLock { $0.append(((c1 - c0) * 1000, (c2 - c1) * 1000)) }
                        return TileTexture(texture: tex, uv: uv)
                    }, completion: { [weak self] result in
                        self?.vectorTileArrived(key, generation: generation, start: start, result: result)
                    })
                    pumpVectorTiles()
                } catch {
                    guard let self, detail.vector.generation == generation, detail.vector.snapshotting[key] == start else { return }
                    let vector = detail.vector
                    vector.snapshotting[key] = nil
                    if case DecodeError.cancelled? = error as? DecodeError {
                        vector.skipped += 1
                    } else if error is WebSVGRenderer.PageChanged, let meta, let url = detail.url {
                        // The file changed on disk: tiles of the old page go, the grid is made again.
                        let active = vector.active
                        vector.reset()
                        detail.tiles.removeAll()
                        if active { updateVectorTiles(url, meta: meta) }
                        return
                    } else {
                        vector.failed.insert(key)
                        vector.failedCount += 1
                    }
                    pumpVectorTiles()
                }
            }
            // A snapshot that never comes back (WebKit stuck) must not hold its slot forever.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Tuning.vectorTileTimeout))
                guard let self, detail.vector.generation == generation, detail.vector.snapshotting[key] == start else { return }
                detail.vector.snapshotting[key] = nil
                detail.vector.failed.insert(key)
                detail.vector.failedCount += 1
                pumpVectorTiles()
            }
        }
    }

    private func vectorTileArrived(_ key: TileKey, generation: Int, start: CFTimeInterval, result: Result<TileTexture, Error>) {
        let vector = detail.vector
        guard vector.generation == generation else { return }
        vector.copying[key] = nil
        vector.coreTickets[key] = nil
        switch result {
        case .success(let tile):
            // Kept even if the view moved on: it covers when the view comes back, until evicted.
            detail.tiles.put(tile, for: key)
            vector.drawMs.append((CACurrentMediaTime() - start) * 1000)
            metalView.setNeedsRender()
        case .failure(let error):
            if case DecodeError.cancelled? = error as? DecodeError { vector.skipped += 1 } else {
                vector.failed.insert(key)
                vector.failedCount += 1
            }
        }
        // At rest the wanted set changes (the look-ahead fades, the ring goes all around): work it out again.
        if CACurrentMediaTime() - vector.lastEvent > Tuning.vectorPanIdle { planVectorTiles(sampleMotion: false) } else { pumpVectorTiles() }
    }

    /// Tile quads over the whole-document drawing: coarser tiles first, then finer ones already drawn (zooming out),
    /// then the wanted level.
    func vectorTileQuads(viewport vp: Viewport, viewSize: CGSize) -> [Quad] {
        let vector = detail.vector
        guard vector.active, let grid = vector.grid, let meta, meta.isVector, !galleryOpen else { return [] }
        let level = grid.level(scale: vp.scale)
        let coarsest = coarsestVectorLevel(grid)
        let visible = grid.visible(TilePlanner.visibleRect(viewport: vp, view: viewSize, imageSize: meta.orientedSize))
        var fine: [(TileKey, TileTexture)] = [], finer: [(TileKey, TileTexture)] = []
        var coarse: [TileKey: TileTexture] = [:]
        for key in grid.keys(level: level, visible: visible, center: .zero) {
            if let tile = detail.tiles.peek(key) { fine.append((key, tile)); continue }
            let kids = grid.children(key).compactMap { kid in detail.tiles.peek(kid).map { (kid, $0) } }
            finer += kids
            if kids.count == grid.children(key).count && !kids.isEmpty { continue }
            var up = key
            while let parent = grid.parent(up), parent.level <= coarsest {
                up = parent
                if let tile = detail.tiles.peek(parent) { coarse[parent] = tile; break }
            }
        }
        let ordered = coarse.sorted { $0.key.level > $1.key.level }.map { ($0.key, $0.value) } + finer + fine
        let rotation = Double(vp.quarterTurns) * .pi / 2 + fx.liveRotation
        return ordered.map { key, tile in
            let r = grid.docRect(key)
            var center = vp.viewPoint(CGPoint(x: r.midX, y: r.midY), view: viewSize)
            center.x += bounceOffset
            return Quad.placed(texture: tile.texture, center: center, size: CGSize(width: r.width * vp.scale, height: r.height * vp.scale),
                               rotation: rotation, viewSize: viewSize, uvRect: tile.uv)
        }
    }

    /// Visible tiles of the wanted level drawn (for the status line and scripts).
    var vectorTilesShown: Int {
        let vector = detail.vector
        guard vector.active, let grid = vector.grid, let meta else { return 0 }
        let vp = effectiveViewport
        let visible = grid.visible(TilePlanner.visibleRect(viewport: vp, view: viewSize, imageSize: meta.orientedSize))
        return grid.keys(level: grid.level(scale: vp.scale), visible: visible, center: .zero).filter { detail.tiles.contains($0) }.count
    }

    /// Every visible tile of the wanted level is drawn and nothing is being drawn.
    var vectorTilesSettled: Bool {
        let vector = detail.vector
        guard vector.active, let grid = vector.grid, let meta else { return false }
        let vp = effectiveViewport
        let visible = grid.visible(TilePlanner.visibleRect(viewport: vp, view: viewSize, imageSize: meta.orientedSize))
        return !vector.isBusy && grid.keys(level: grid.level(scale: vp.scale), visible: visible, center: .zero).allSatisfy { detail.tiles.contains($0) }
    }
}
