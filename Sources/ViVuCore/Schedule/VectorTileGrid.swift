import CoreGraphics
import Foundation

/// Tiles of a zoomed-in SVG (docs/TECH_SPEC.md §4.5). A vector has no native resolution, so the tile pyramid is laid
/// over a virtual image: the page the renderer draws on (WebKit's laid-out page, CSS px) magnified 2^shift times.
/// Level L tiles then hold `tileSide` texels each spanning 2^L virtual px, and the usual "never shrunk more than 2×"
/// level choice (`TilePlanner.level`) gives tiles at screen resolution for any zoom, with no negative levels.
///
/// Every tile edge lies on a multiple of 2^L virtual px = 2^(L−shift) page px, and its padded read on one output pixel
/// more: neighbouring tiles cut from the page at the same pixel phase, so they meet without seams.
public struct VectorTileGrid: Sendable, Equatable {
    /// The renderer's page, its own pixels (WebKit: the laid-out page; CoreSVG: a page of the same shape).
    public let page: CGSize
    /// The document as the viewer places it (`ImageMeta.orientedSize`).
    public let doc: PixelSize
    public let tileSide: Int
    public let shift: Int
    public let virtualSize: PixelSize
    public let maxLevel: Int

    public init(page: CGSize, doc: PixelSize, tileSide: Int, shift: Int = Tuning.vectorMagnifyShift,
                baseLongSide: Int = Tuning.vectorBaseLongSide) {
        self.page = page
        self.doc = doc
        self.tileSide = tileSide
        self.shift = shift
        let magnify = Double(1 << shift)
        virtualSize = PixelSize(width: max(1, Int((page.width * magnify).rounded(.up))),
                                height: max(1, Int((page.height * magnify).rounded(.up))))
        var level = 0
        while virtualSize.longSide >> (level + 1) >= baseLongSide { level += 1 }
        maxLevel = level
    }

    /// A page the shape of the document, for renderers that draw from unit rects (CoreSVG).
    public static func syntheticPage(doc: PixelSize) -> CGSize {
        let long = Double(doc.longSide)
        let k = min(max(long, Tuning.svgLayoutSide.lowerBound), Tuning.svgLayoutSide.upperBound) / long
        return CGSize(width: Double(doc.width) * k, height: Double(doc.height) * k)
    }

    private var magnify: Double { Double(1 << shift) }
    /// Virtual px per document px, per axis.
    public var kx: Double { page.width * magnify / Double(doc.width) }
    public var ky: Double { page.height * magnify / Double(doc.height) }

    /// Level for a viewport scale (device px per document px).
    public func level(scale: Double) -> Int {
        let long = max(page.width, page.height) * magnify / Double(doc.longSide)
        return TilePlanner.level(scale: scale / long, maxLevel: maxLevel)
    }

    /// Virtual rect covering a document rect.
    public func visible(_ rect: PixelRect) -> PixelRect {
        guard !rect.isEmpty else { return PixelRect(x: 0, y: 0, width: 0, height: 0) }
        let x0 = Int((Double(rect.x) * kx).rounded(.down)), y0 = Int((Double(rect.y) * ky).rounded(.down))
        let x1 = Int((Double(rect.maxX) * kx).rounded(.up)), y1 = Int((Double(rect.maxY) * ky).rounded(.up))
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(PixelRect(size: virtualSize))
    }

    /// Tiles at `level` covering `visible` (virtual px) plus `ring`, nearest to `center` (virtual px) first.
    public func keys(level: Int, visible: PixelRect, ring: Int = 0, center: CGPoint) -> [TileKey] {
        TilePlanner.tiles(level: level, visible: visible, imageSize: virtualSize, ring: ring, center: center, tileSize: tileSide)
    }

    /// The tile's own virtual rect.
    public func core(_ key: TileKey) -> PixelRect { TilePlanner.rect(of: key, imageSize: virtualSize, tileSize: tileSide) }

    /// Virtual rect to draw (the tile grown by one output pixel on each side) and the tile's uv inside it.
    public func padded(_ key: TileKey) -> (read: PixelRect, uv: CGRect) {
        TilePlanner.paddedRead(of: key, imageSize: virtualSize, tileSize: tileSide)
    }

    /// A virtual rect in page px (exact: a power-of-two division).
    public func pageRect(_ read: PixelRect) -> CGRect {
        CGRect(x: Double(read.x) / magnify, y: Double(read.y) / magnify, width: Double(read.width) / magnify, height: Double(read.height) / magnify)
    }

    /// A virtual rect as a unit rect of the document.
    public func unitRect(_ read: PixelRect) -> CGRect {
        let w = page.width * magnify, h = page.height * magnify
        return CGRect(x: Double(read.x) / w, y: Double(read.y) / h, width: Double(read.width) / w, height: Double(read.height) / h)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Output pixels for a read at `level`.
    public func outSize(_ read: PixelRect, level: Int) -> PixelSize {
        let span = 1 << level
        return PixelSize(width: max(1, (read.width + span - 1) / span), height: max(1, (read.height + span - 1) / span))
    }

    /// The tile's own rect in document px (where it is placed on screen). Neighbours share edges exactly.
    public func docRect(_ key: TileKey) -> CGRect {
        let r = core(key)
        return CGRect(x: Double(r.x) / kx, y: Double(r.y) / ky, width: Double(r.width) / kx, height: Double(r.height) / ky)
    }

    public func parent(_ key: TileKey) -> TileKey? {
        key.level < maxLevel ? TileKey(level: key.level + 1, col: key.col >> 1, row: key.row >> 1) : nil
    }

    /// The (up to four) finer tiles that make up `key`.
    public func children(_ key: TileKey) -> [TileKey] {
        guard key.level > 0 else { return [] }
        let span = tileSide << (key.level - 1)
        let cols = (virtualSize.width + span - 1) / span, rows = (virtualSize.height + span - 1) / span
        var out: [TileKey] = []
        for dr in 0...1 { for dc in 0...1 {
            let c = key.col * 2 + dc, r = key.row * 2 + dr
            if c < cols && r < rows { out.append(TileKey(level: key.level - 1, col: c, row: r)) }
        } }
        return out
    }

    /// The coarsest level whose texels are finer than a whole-document drawing `baseLongSide` px long.
    public func coarsestSharperThan(baseLongSide: Int) -> Int {
        var level = maxLevel
        while level > 0 && Double(virtualSize.longSide) / Double(1 << level) <= Double(baseLongSide) { level -= 1 }
        return level
    }

    /// Where the tile itself lies in its drawing of `out` pixels (whole output px per 2^level virtual px from the
    /// read's corner; the drawing's last pixel row or column may hold less than a full pixel of content).
    public func uv(_ key: TileKey, read: PixelRect, out: PixelSize) -> CGRect {
        let core = core(key)
        let span = Double(1 << key.level)
        return CGRect(x: Double(core.x - read.x) / span / Double(out.width), y: Double(core.y - read.y) / span / Double(out.height),
                      width: Double(core.width) / span / Double(out.width), height: Double(core.height) / span / Double(out.height))
    }

    /// Output px per page px at `level`.
    public func outputPerPage(level: Int) -> Double { Double(1 << shift) / Double(1 << level) }

    /// GPU bytes of one tile (padded, with mipmaps).
    public var tileBytes: Int { (tileSide + 2) * (tileSide + 2) * 4 * 4 / 3 }

    /// Tiles a cache of `budgetBytes` holds, minus a little slack for the ones arriving.
    public func capacity(budgetBytes: Int) -> Int { max(4, budgetBytes / tileBytes - 2) }
}

/// How fast and where the view is moving while panning, to draw the tiles it is about to show first.
public struct PanMotion: Sendable {
    /// Document px per second.
    public private(set) var velocity = CGVector.zero
    public var momentum = false
    private var last: (center: CGPoint, scale: Double, time: Double)?

    public init() {}

    public mutating func sample(center: CGPoint, scale: Double, time: Double) {
        defer { last = (center, scale, time) }
        guard let last, abs(scale / last.scale - 1) <= 0.01, time - last.time <= Tuning.vectorPanIdle else {
            velocity = .zero
            return
        }
        let dt = max(time - last.time, 1.0 / 240)
        let v = CGVector(dx: (center.x - last.center.x) / dt, dy: (center.y - last.center.y) / dt)
        velocity = CGVector(dx: velocity.dx * 0.5 + v.dx * 0.5, dy: velocity.dy * 0.5 + v.dy * 0.5)
    }

    /// Where the view will be shortly (document px from now), each axis within ±`cap`; zero once it stopped.
    public func lead(at now: Double, cap: CGSize) -> CGVector {
        guard let last, now - last.time <= Tuning.vectorPanIdle else { return .zero }
        let h = Tuning.vectorTileLookahead, tau = Tuning.vectorPanDecay
        // Momentum slows down on its own: how far it still goes in the look-ahead time.
        let k = momentum ? tau * (1 - exp(-h / tau)) : h
        func clamp(_ v: Double, _ c: Double) -> Double { min(max(v, -c), c) }
        return CGVector(dx: clamp(velocity.dx * k, cap.width), dy: clamp(velocity.dy * k, cap.height))
    }
}

/// Which vector tiles to have, in the order to draw them (docs/TECH_SPEC.md §4.5).
public enum VectorTilePlan {
    /// 1. When many visible tiles are missing and nothing coarser covers them: tiles `Tuning.vectorCoverLevels`
    ///    levels up first (each covers 4^n tiles, so the view is readable soon); 2. the visible tiles, nearest to
    ///    where the view is heading first; 3. a ring of one tile, only on the leading sides while moving, nearest
    ///    first, as much as fits in 80% of the cache. Failed tiles are left out; the list never holds more than the
    ///    cache can.
    /// `coarsest`: the coarsest level still sharper than the whole-document drawing under the tiles (coarser tiles
    /// would only blur it).
    public static func wanted(grid: VectorTileGrid, level: Int, visible: PixelRect, lead: CGVector, center: CGPoint,
                              isCached: (TileKey) -> Bool, failed: Set<TileKey> = [], capacity: Int,
                              coarsest: Int? = nil) -> [TileKey] {
        guard !visible.isEmpty else { return [] }
        let aim = CGPoint(x: center.x + lead.dx / 2, y: center.y + lead.dy / 2)
        let fine = grid.keys(level: level, visible: visible, center: aim)
        let fineSet = Set(fine)
        var coarse: [TileKey] = []
        let missing = fine.filter { !isCached($0) }
        if missing.count > Tuning.vectorCoarseFirst {
            let top = min(level + Tuning.vectorCoverLevels, grid.maxLevel, coarsest ?? grid.maxLevel)
            var seen = Set<TileKey>()
            for key in missing where top > level {
                var cover = key
                while cover.level < top, let up = grid.parent(cover) {
                    cover = up
                    if isCached(cover) { break }
                }
                // A cover already drawn stays wanted too: the plan marks wanted tiles as recently used, so the cache
                // does not evict it for fine tiles and then draw it again, round and round, when the view needs
                // more fine tiles than the cache holds.
                if seen.insert(cover).inserted { coarse.append(cover) }
            }
        }
        // Ring: around the view at rest, ahead of it (and the stretch in between) while moving.
        let span = grid.tileSide << level
        let still = abs(lead.dx) < Double(span) / 4 && abs(lead.dy) < Double(span) / 4
        var area = visible
        if still {
            area = PixelRect(x: visible.x - span, y: visible.y - span, width: visible.width + 2 * span, height: visible.height + 2 * span)
        } else {
            let ahead = PixelRect(x: visible.x + Int(lead.dx), y: visible.y + Int(lead.dy), width: visible.width, height: visible.height)
            let x0 = min(visible.x, ahead.x), y0 = min(visible.y, ahead.y)
            let x1 = max(visible.maxX, ahead.maxX), y1 = max(visible.maxY, ahead.maxY)
            area = PixelRect(x: x0 - (lead.dx < 0 ? span : 0), y: y0 - (lead.dy < 0 ? span : 0),
                             width: x1 - x0 + (lead.dx != 0 ? span : 0), height: y1 - y0 + (lead.dy != 0 ? span : 0))
        }
        area = area.intersection(PixelRect(size: grid.virtualSize))
        let leadAim = CGPoint(x: center.x + lead.dx, y: center.y + lead.dy)
        let ring = grid.keys(level: level, visible: area, center: leadAim).filter { !fineSet.contains($0) }
        var out = (coarse + fine).filter { !failed.contains($0) }
        // As much of the ring as fits in 80% of the cache, nearest first (the rest keeps tiles of places just left).
        // All or nothing, a full-screen 5K view with 1536 px tiles and the default budget had no ring at rest, so
        // every pan started on blurry tiles.
        let room = Int(0.8 * Double(capacity)) - out.count
        if room > 0 { out += ring.filter { !failed.contains($0) }.prefix(room) }
        return Array(out.prefix(capacity))
    }
}
