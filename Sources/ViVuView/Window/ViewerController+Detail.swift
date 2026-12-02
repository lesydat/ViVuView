import AppKit
import UniformTypeIdentifiers
import ViVuCore
import ViVuRender

/// Full-resolution detail for the current image (docs/TECH_SPEC.md §4.2 stage 2, §4.3 tiles).
@MainActor
final class DetailState {
    var url: URL?
    var tier: ImageTier?
    /// Tier S: full-resolution single texture being decoded.
    var fullTicket: DecodeTicket?
    /// Tiers M / L: the region source and its build job.
    var source: RegionSource?
    var sourceTicket: DecodeTicket?
    var buildFailed = false
    var tiles: TileCache
    var pending: [TileKey: DecodeTicket] = [:]
    var dwellTask: Task<Void, Never>?
    /// The user stayed on this image long enough: build detail as soon as its pixels are in.
    var dwelled = false
    /// SVG zoomed in past the whole-document drawing: tiles at screen resolution (kept in `tiles`).
    let vector = VectorTileState()

    init(budgetMB: Int) { tiles = TileCache(budgetBytes: budgetMB << 20) }

    var isBuilding: Bool { sourceTicket != nil || fullTicket != nil }

    func reset() {
        fullTicket?.cancel()
        sourceTicket?.cancel()
        pending.values.forEach { $0.cancel() }
        pending = [:]
        dwellTask?.cancel()
        vector.reset()
        fullTicket = nil
        sourceTicket = nil
        source = nil
        tier = nil
        buildFailed = false
        dwelled = false
        tiles.removeAll()
        url = nil
    }
}

extension ViewerController {
    /// Stage-1 pixels are being magnified on screen.
    var needsDetail: Bool {
        guard let texture else { return false }
        return effectiveViewport.scale / max(texture.coverage, 0.0001) > Tuning.detailTrigger
    }

    /// The current image changed: drop the old detail, start the dwell timer for the new one.
    func detailImageChanged(_ url: URL) {
        detail.reset()
        detail.url = url
        detail.dwellTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Tuning.detailDwell))
            guard let self, !Task.isCancelled, detail.url == url else { return }
            detail.dwelled = true
            updateDetail()
        }
    }

    /// Called after zoom, pan, rotation, decode results and the dwell timer.
    func updateDetail() {
        let dwelled = detail.dwelled
        // The pixels on screen must belong to the current file: while a new image decodes, the previous
        // picture (and its meta) is still shown.
        // They must also be the screen-size decode, not the stage-0 thumbnail: its meta is a stand-in (no type, so
        // not animated, not vector) and deciding from it started a full ImageIO decode of huge TIFF/PSB files
        // next to the own reader that was still making the fit picture.
        guard let url = currentURL, detail.url == url, nav.shownURL == url, nav.slots[url]?.screen != nil,
              let meta, let texture, !galleryOpen, !meta.isAnimated else { return }
        if detail.source == nil, let own = nav.slots[url]?.source {
            // Huge TIFF/PSB: the reader that made the fit picture zooms too (tier L-A).
            detail.source = own
            detail.tier = .region
        }
        // A vector is re-drawn at the zoomed size whatever size it declares: a diagram declaring 18880×27088 was
        // sent down the huge-raster path (tiles from a full decode), which failed.
        let tier = detail.tier ?? (meta.isVector ? .single : ImageTier.classify(meta.orientedSize, maxTextureSide: renderer.maxTextureSide))
        detail.tier = tier
        let needs = needsDetail
        switch tier {
        case .single where meta.isVector:
            updateVectorDetail(url, meta: meta, texture: texture)
        case .single:
            // RAW shown from its embedded preview is only developed when zooming past the preview: developing
            // just because the user paused would change the colours under them (docs/TECH_SPEC.md §4.2).
            let isRaw = UTType(meta.uti)?.conforms(to: .rawImage) == true
            let trigger = isRaw && settings.rawMode == .embeddedPreview ? needs : (needs || dwelled)
            guard texture.coverage < 0.999, trigger, detail.fullTicket == nil else { return }
            startFullDecode(url)
        case .ramPyramid, .subsampled, .region:
            if detail.source == nil {
                if (needs || dwelled) && detail.sourceTicket == nil && !detail.buildFailed { buildSource(url, tier: tier) }
            } else if needs {
                planTiles()
            }
        }
        updateStatus()
    }

    /// SVG: re-drawn at the zoomed size (up to `VectorImage.maxSide`) instead of a fixed "full" decode; zoomed in
    /// further, the part on screen is drawn again at screen resolution (`updateVectorTiles`, ViewerController+VectorTiles.swift).
    private func updateVectorDetail(_ url: URL, meta: ImageMeta, texture: DecodedTexture) {
        let shown = effectiveViewport.scale * Double(meta.orientedSize.longSide)
        let have = Double(max(texture.texture.width, texture.texture.height))
        guard shown > have * Tuning.detailTrigger else { stopVectorTiles(); return }
        // Past what one whole drawing holds (or already there), or a big file (drawn by WebKit): tiles of what is on
        // screen at screen resolution (ViewerController+VectorTiles.swift). A 6 MB diagram drawn whole at 8192 px
        // took 2 s in WebKit; one 1024 px tile ~7 ms.
        if have >= Double(VectorImage.maxSide) || shown > Double(VectorImage.maxSide) || meta.fileSize > VectorImage.largeFileBytes {
            updateVectorTiles(url, meta: meta)
            return
        }
        stopVectorTiles()
        guard detail.fullTicket == nil else { return }
        let side = min(VectorImage.maxSide, Int(shown * 1.25))
        startFullDecode(url) {
            let (pixels, meta) = try VectorImage.render(url, longSide: side)
            return (pixels, meta, Double(pixels.width) / Double(max(1, meta.orientedSize.width)))
        }
    }

    private func startFullDecode(_ url: URL, decode: (@Sendable () throws -> (PixelBuffer, ImageMeta, Double))? = nil) {
        let renderer = renderer
        detail.fullTicket = scheduler.submit(.interactive, priority: .high, work: { isCancelled in
            let state = Signposts.decode.beginInterval("Decode", id: Signposts.decode.makeSignpostID(), "full \(url.lastPathComponent)")
            defer { Signposts.decode.endInterval("Decode", state) }
            let (pixels, meta, coverage) = try decode?() ?? (try ImageIODecoder.fullDecode(url), try ImageIODecoder.meta(url), 1)
            if isCancelled() { throw DecodeError.cancelled }
            return DecodedTexture(texture: try renderer.makeTexture(pixels), meta: meta, coverage: coverage)
        }, completion: { [weak self] result in
            guard let self, detail.url == url else { return }
            detail.fullTicket = nil
            guard case .success(let full) = result else { return }
            nav.slots[url]?.screen = full
            showDecoded(full, url: url, isNewImage: false)
            // A vector may have been zoomed further while it was drawing.
            if full.meta.isVector { updateDetail() }
            updateStatus()
        })
    }

    private func buildSource(_ url: URL, tier: ImageTier) {
        detail.sourceTicket = scheduler.submit(.interactive, priority: .high, work: { isCancelled in
            let state = Signposts.tiles.beginInterval("FitDecode", id: Signposts.tiles.makeSignpostID(), "pyramid \(url.lastPathComponent)")
            defer { Signposts.tiles.endInterval("FitDecode", state) }
            let meta = try ImageIODecoder.meta(url)
            let source: RegionSource
            switch tier {
            case .subsampled(let factor):
                let pixels = try ImageIODecoder.subsampledDecode(url, factor: factor)
                if isCancelled() { throw DecodeError.cancelled }
                source = try RAMPyramidSource(pixels: pixels, meta: meta, baseFactor: factor)
            default:
                let pixels = try ImageIODecoder.fullDecode(url)
                if isCancelled() { throw DecodeError.cancelled }
                source = try RAMPyramidSource(pixels: pixels, meta: meta)
            }
            return SourceBox(source: source)
        }, completion: { [weak self] result in
            guard let self, detail.url == url else { return }
            detail.sourceTicket = nil
            switch result {
            case .success(let box):
                detail.source = box.source
                // Neighbours waited while this huge decode ran.
                refreshPreload()
                if needsDetail { planTiles() }
            case .failure:
                detail.buildFailed = true
            }
            updateStatus()
            metalView.setNeedsRender()
        })
    }

    /// Requests the tiles the view needs (± one ring) and cancels the ones it no longer needs.
    func planTiles() {
        guard let source = detail.source else { return }
        let vp = effectiveViewport
        let size = source.fullSize
        let level = TilePlanner.level(scale: vp.scale, maxLevel: source.maxLevel)
        let visible = TilePlanner.visibleRect(viewport: vp, view: viewSize, imageSize: size)
        let center = vp.imagePoint(CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), view: viewSize)
        let wanted = TilePlanner.tiles(level: level, visible: visible, imageSize: size, ring: 1, center: center)
        let wantedSet = Set(wanted)
        for (key, ticket) in detail.pending where !wantedSet.contains(key) {
            ticket.cancel()
            detail.pending[key] = nil
        }
        let renderer = renderer
        let url = detail.url
        for (rank, key) in wanted.enumerated() where !detail.tiles.contains(key) && detail.pending[key] == nil {
            let (read, uv) = TilePlanner.paddedRead(of: key, imageSize: size)
            detail.pending[key] = scheduler.submit(.background, priority: rank < 6 ? .veryHigh : .high, work: { isCancelled in
                if isCancelled() { throw DecodeError.cancelled }
                let state = Signposts.tiles.beginInterval("RegionDecode", id: Signposts.tiles.makeSignpostID(), "\(key)")
                defer { Signposts.tiles.endInterval("RegionDecode", state) }
                let pixels = try source.read(rect: read, level: key.level)
                if isCancelled() { throw DecodeError.cancelled }
                return TileTexture(texture: try renderer.makeTexture(pixels, mipmapped: false), uv: uv)
            }, completion: { [weak self] result in
                guard let self, detail.url == url else { return }
                detail.pending[key] = nil
                if case .success(let tile) = result {
                    detail.tiles.put(tile, for: key)
                    metalView.setNeedsRender()
                }
            })
        }
    }

    /// Tile quads to draw over the base picture: coarser cached ancestors first, then the wanted level.
    func detailQuads(viewport vp: Viewport, viewSize: CGSize, pixelGrid: Bool = false) -> [Quad] {
        guard let source = detail.source, !galleryOpen, needsDetail else { return [] }
        let size = source.fullSize
        let level = TilePlanner.level(scale: vp.scale, maxLevel: source.maxLevel)
        let visible = TilePlanner.visibleRect(viewport: vp, view: viewSize, imageSize: size)
        var fine: [(TileKey, TileTexture)] = []
        var coarse: [TileKey: TileTexture] = [:]
        for key in TilePlanner.tiles(level: level, visible: visible, imageSize: size, center: .zero) {
            if let tile = detail.tiles.peek(key) { fine.append((key, tile)); continue }
            var parent = key
            while parent.level < source.maxLevel {
                parent = TileKey(level: parent.level + 1, col: parent.col / 2, row: parent.row / 2)
                if let tile = detail.tiles.peek(parent) { coarse[parent] = tile; break }
            }
        }
        let ordered = coarse.sorted { $0.key.level > $1.key.level }.map { ($0.key, $0.value) } + fine
        return TileLayer.quads(ordered, imageSize: size, viewport: vp, viewSize: viewSize,
                               extraRotation: fx.liveRotation, offsetX: bounceOffset, pixelGrid: pixelGrid)
    }

    /// Status bar note for large images.
    var detailStatus: String? {
        if case .subsampled(let factor) = detail.tier, detail.source != nil { return String(localized: "status.maxResolution", defaultValue: "max 1/\(factor)") }
        if detail.sourceTicket != nil { return String(localized: "status.loadingDetail", defaultValue: "loading detail…") }
        if detail.buildFailed { return String(localized: "status.fullResolutionUnavailable", defaultValue: "full resolution unavailable") }
        if let tiff = tiffSource, tiff.stretchRange != nil {
            return tiff.stretchEnabled ? String(localized: "status.stretched", defaultValue: "stretched") : String(localized: "status.linear", defaultValue: "linear")
        }
        return nil
    }

    // MARK: Loading spinner

    /// The user is waiting for pixels (docs/UI_SPEC.md §11): the picture itself is loading, or the view is zoomed in
    /// past what is sharp and the sharper version is still being made (the full-resolution pyramid, a full decode, the
    /// tile under the middle of the view). Fit, a huge picture is already sharp while its full resolution builds.
    var isWaitingForPixels: Bool {
        guard !galleryOpen else { return false }
        if isLoading { return true }
        guard let meta, texture != nil else { return false }
        let vp = effectiveViewport
        let size = meta.orientedSize
        var middle = vp.imagePoint(CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), view: viewSize)
        middle.x = min(max(middle.x, 0), Double(max(0, size.width - 1)))
        middle.y = min(max(middle.y, 0), Double(max(0, size.height - 1)))
        let vector = detail.vector
        if vector.active {
            // The page is being loaded and laid out by WebKit (a second or two for a big diagram).
            guard let grid = vector.grid else { return !vector.unavailable && (vector.gridTicket != nil || vector.gridTask != nil) }
            guard vector.isBusy else { return false }
            let level = grid.level(scale: vp.scale)
            let point = PixelRect(x: Int(middle.x), y: Int(middle.y), width: 1, height: 1)
            guard let key = grid.keys(level: level, visible: grid.visible(point), center: .zero).first else { return false }
            let kids = grid.children(key)
            return !detail.tiles.contains(key) && !(!kids.isEmpty && kids.allSatisfy { detail.tiles.contains($0) })
        }
        guard needsDetail else { return false }
        if detail.isBuilding { return true }
        guard let source = detail.source, !detail.pending.isEmpty else { return false }
        let level = TilePlanner.level(scale: vp.scale, maxLevel: source.maxLevel)
        let span = Double(TilePlanner.tileSize << level)
        return !detail.tiles.contains(TileKey(level: level, col: Int(middle.x / span), row: Int(middle.y / span)))
    }

    /// `restart`: another image just became current.
    func updateLoadingSpinner(restart: Bool = false) {
        loadingSpinner.update(waiting: isWaitingForPixels, restart: restart)
    }

    /// The TIFF reader behind the current image, if any.
    var tiffSource: TIFFRegionSource? {
        let source = detail.source ?? currentURL.flatMap { nav.slots[$0]?.source }
        return (source as? TIFFRegionSource) ?? ((source as? HybridSource)?.base as? TIFFRegionSource)
    }

    /// Key E: contrast stretch on/off for 16-bit and float images; the picture is decoded again.
    func toggleStretch() {
        guard let tiff = tiffSource, tiff.stretchRange != nil, let url = currentURL else { NSSound.beep(); return }
        tiff.stretchEnabled.toggle()
        // Everything decoded with the old mapping goes; the reader keeps the new setting.
        detail.reset()
        detail.url = url
        if let slot = nav.slots[url] {
            slot.screen = nil
            slot.thumb = nil
            slot.source = nil
        }
        nav.shownURL = nil
        refreshPreload()
        updateStatus()
    }
}

/// Region sources are Sendable; boxing keeps the generic `submit` happy with an existential.
struct SourceBox: Sendable {
    let source: RegionSource
}

// MARK: Measuring (bench-pan)

extension ViewerController {
    /// Share of the view (inside the picture) drawn at screen resolution or better, sampled on a 64×36 grid.
    func vectorSharpCoverage(viewSize: CGSize) -> Double {
        guard let meta, meta.isVector, let texture else { return 0 }
        let vp = effectiveViewport
        let doc = meta.orientedSize
        if Double(max(texture.texture.width, texture.texture.height)) >= vp.scale * Double(doc.longSide) / Tuning.detailTrigger { return 1 }
        let sharp = vectorSharpRects()
        var inside = 0, covered = 0
        for j in 0..<36 {
            for i in 0..<64 {
                let p = vp.imagePoint(CGPoint(x: (Double(i) + 0.5) / 64 * viewSize.width, y: (Double(j) + 0.5) / 36 * viewSize.height), view: viewSize)
                guard p.x >= 0, p.y >= 0, p.x < Double(doc.width), p.y < Double(doc.height) else { continue }
                inside += 1
                if sharp.contains(where: { $0.contains(p) }) { covered += 1 }
            }
        }
        return inside == 0 ? 1 : Double(covered) / Double(inside)
    }

    /// Document rects drawn at screen resolution for the current zoom: tiles of the wanted level (or finer).
    func vectorSharpRects() -> [CGRect] {
        let vector = detail.vector
        guard vector.active, let grid = vector.grid, let meta else { return [] }
        let vp = effectiveViewport
        let visible = grid.visible(TilePlanner.visibleRect(viewport: vp, view: viewSize, imageSize: meta.orientedSize))
        var rects: [CGRect] = []
        for key in grid.keys(level: grid.level(scale: vp.scale), visible: visible, center: .zero) {
            if detail.tiles.contains(key) { rects.append(grid.docRect(key)); continue }
            rects += grid.children(key).filter { detail.tiles.contains($0) }.map { grid.docRect($0) }
        }
        return rects
    }

    /// A pan as a trackpad sends it (`momentum`: after the finger lifted).
    func benchPan(by delta: CGVector, momentum: Bool) {
        pan(by: delta, momentum: momentum)
    }

    var vectorBenchCounters: String {
        let v = detail.vector
        let copies = v.copyTimes.withLock { $0 }
        return "tiles started \(v.started) skipped \(v.skipped) failed \(v.failedCount), draw \(BenchRunner.stats(v.drawMs)); snap \(BenchRunner.stats(v.snapMs)); place \(BenchRunner.stats(copies.map(\.place))); texture \(BenchRunner.stats(copies.map(\.texture)))"
    }
}
