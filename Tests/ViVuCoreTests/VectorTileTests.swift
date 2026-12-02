import CoreGraphics
import Testing
@testable import ViVuCore

/// Tiles of a zoomed-in SVG (docs/TECH_SPEC.md §4.5), with the numbers of a real 6 MB diagram: declared 18880×27088,
/// laid out by WebKit at 11419.44×16384 CSS px.
@Suite struct VectorTileTests {
    let grid = VectorTileGrid(page: CGSize(width: 11419.444056674665, height: 16384), doc: PixelSize(width: 18880, height: 27088),
                              tileSide: 1024, shift: 10, baseLongSide: 5120)

    @Test func virtualImageAndLevels() {
        #expect(grid.virtualSize.height == 1 << 24)
        #expect(grid.maxLevel == 11)
        // 100% on a 2× screen: tiles of 2^8 virtual px per texel, never magnified, shrunk at most 2×.
        #expect(grid.level(scale: 2) == 8)
        #expect(grid.level(scale: 64) == 3)
        #expect(grid.level(scale: 0.0001) == 11)
        for scale in [0.3, 1, 2, 5, 17, 64] {
            let level = grid.level(scale: scale)
            let devicePerTexel = scale / grid.ky * Double(1 << level)
            #expect(devicePerTexel > 0.5 && devicePerTexel <= 1.0001 || level == 0)
        }
    }

    /// Seams: every padded read starts and ends on whole output pixels of the page at its level, so neighbouring
    /// tiles are cut from the page at the same pixel phase.
    @Test func paddedReadsSitOnWholeOutputPixels() {
        for level in 0...grid.maxLevel {
            for (col, row) in [(0, 0), (1, 2), (3, 1), (5, 7)] {
                let key = TileKey(level: level, col: col, row: row)
                guard !grid.core(key).isEmpty else { continue }
                let (read, uv) = grid.padded(key)
                let page = grid.pageRect(read)
                let outPerPage = Double(1 << grid.shift) / Double(1 << level)
                for edge in [page.minX, page.minY] {
                    let phase = (edge - edge.rounded(.down)) * outPerPage
                    #expect(abs(phase - phase.rounded()) < 1e-9)
                }
                let out = grid.outSize(read, level: level)
                #expect(out.width == (read.width + (1 << level) - 1) >> level)
                #expect(uv.minX >= 0 && uv.maxX <= 1.0000001 && uv.minY >= 0 && uv.maxY <= 1.0000001)
            }
        }
    }

    @Test func neighboursShareEdgesExactly() {
        let a = grid.docRect(TileKey(level: 8, col: 3, row: 4))
        let right = grid.docRect(TileKey(level: 8, col: 4, row: 4))
        let below = grid.docRect(TileKey(level: 8, col: 3, row: 5))
        #expect(a.maxX == right.minX)
        #expect(a.maxY == below.minY)
    }

    @Test func visibleCoversTheDocumentRect() {
        let doc = PixelRect(x: 7000, y: 12000, width: 2560, height: 1440)
        let v = grid.visible(doc)
        #expect(Double(v.x) <= 7000 * grid.kx && Double(v.maxX) >= 9560 * grid.kx)
        #expect(Double(v.y) <= 12000 * grid.ky && Double(v.maxY) >= 13440 * grid.ky)
        let keys = grid.keys(level: 8, visible: v, center: .zero)
        #expect(!keys.isEmpty)
        // Every visible doc corner falls in some tile.
        for p in [CGPoint(x: 7000, y: 12000), CGPoint(x: 9559, y: 13439)] {
            #expect(keys.contains { grid.docRect($0).contains(p) })
        }
    }

    @Test func parentsAndChildren() {
        let key = TileKey(level: 5, col: 9, row: 4)
        for child in grid.children(key) { #expect(grid.parent(child) == key) }
        #expect(grid.children(key).count == 4)
        #expect(grid.parent(TileKey(level: grid.maxLevel, col: 0, row: 0)) == nil)
        #expect(grid.children(TileKey(level: 0, col: 0, row: 0)).isEmpty)
        // At the right edge only the children inside the image exist.
        let edge = TileKey(level: 11, col: (grid.virtualSize.width - 1) / (1024 << 11), row: 0)
        #expect(grid.children(edge).allSatisfy { !grid.core($0).isEmpty })
    }

    @Test func coreSVGGetsAPageOfTheDocumentsShape() {
        let page = VectorTileGrid.syntheticPage(doc: PixelSize(width: 300, height: 200))
        #expect(page.width == 4096 && abs(page.height - 4096 * 2 / 3) < 1e-9)
        let big = VectorTileGrid.syntheticPage(doc: PixelSize(width: 20000, height: 30000))
        #expect(big.height == 16384)
    }

    @Test func wantedVisibleFirstThenRingAhead() {
        let level = 8
        let visible = grid.visible(PixelRect(x: 7000, y: 12000, width: 2560, height: 1440))
        let center = CGPoint(x: Double(visible.x + visible.width / 2), y: Double(visible.y + visible.height / 2))
        let fine = Set(grid.keys(level: level, visible: visible, center: center))
        // Moving right: the ring is on the right only.
        let span = 1024 << level
        let wanted = VectorTilePlan.wanted(grid: grid, level: level, visible: visible, lead: CGVector(dx: Double(span), dy: 0),
                                           center: center, isCached: { _ in true }, capacity: 200)
        #expect(Set(wanted.prefix(fine.count)) == fine)
        let ring = wanted.dropFirst(fine.count)
        #expect(!ring.isEmpty)
        let minCol = fine.map(\.col).min()!, maxCol = fine.map(\.col).max()!
        #expect(ring.allSatisfy { $0.col > maxCol || ($0.col >= minCol && $0.col <= maxCol) })
        #expect(ring.contains { $0.col > maxCol })
        // At rest: all around.
        let still = VectorTilePlan.wanted(grid: grid, level: level, visible: visible, lead: .zero, center: center,
                                          isCached: { _ in true }, capacity: 200)
        #expect(still.contains { $0.col < minCol })
    }

    /// A cache too small for the whole ring keeps the nearest part of it (it used to drop the ring altogether, so a
    /// full-screen view had nothing drawn around it at rest).
    @Test func ringCutToWhatTheCacheHolds() {
        let level = 8
        let visible = grid.visible(PixelRect(x: 7000, y: 12000, width: 5120, height: 2880))
        let center = CGPoint(x: Double(visible.x + visible.width / 2), y: Double(visible.y + visible.height / 2))
        let fine = grid.keys(level: level, visible: visible, center: center)
        // 80% of the cache: the visible tiles and 10 more.
        let capacity = (fine.count + 10) * 5 / 4
        let wanted = VectorTilePlan.wanted(grid: grid, level: level, visible: visible, lead: .zero, center: center,
                                           isCached: { _ in true }, capacity: capacity)
        #expect(Array(wanted.prefix(fine.count)) == fine)
        let ring = wanted.dropFirst(fine.count)
        #expect(ring.count == Int(0.8 * Double(capacity)) - fine.count && ring.count >= 9)
        // Nearest first: the middle of the view's sides, not its corners.
        let all = grid.keys(level: level, visible: PixelRect(x: visible.x - (1024 << level), y: visible.y - (1024 << level),
                                                             width: visible.width + (2048 << level), height: visible.height + (2048 << level)),
                            center: center).filter { !fine.contains($0) }
        #expect(Array(ring) == Array(all.prefix(ring.count)))
    }

    @Test func coarseFirstOnlyWhenManyAreMissingAndNothingCovers() {
        let level = 8
        let visible = grid.visible(PixelRect(x: 7000, y: 12000, width: 2560, height: 1440))
        let center = CGPoint(x: Double(visible.x), y: Double(visible.y))
        let none = VectorTilePlan.wanted(grid: grid, level: level, visible: visible, lead: .zero, center: center,
                                         isCached: { _ in false }, capacity: 200)
        #expect(none.first?.level == level + Tuning.vectorCoverLevels)
        // A parent already drawn covers: nothing coarser is asked for, and the drawn parents stay wanted (kept in
        // the cache) while the fine tiles come.
        let covered = VectorTilePlan.wanted(grid: grid, level: level, visible: visible, lead: .zero, center: center,
                                            isCached: { $0.level == level + 1 }, capacity: 200)
        #expect(covered.allSatisfy { $0.level == level || $0.level == level + 1 })
        #expect(covered.contains { $0.level == level + 1 })
        // Failed tiles are left out, and the list fits the cache.
        let failed = Set(grid.keys(level: level, visible: visible, center: center).prefix(2))
        let small = VectorTilePlan.wanted(grid: grid, level: level, visible: visible, lead: .zero, center: center,
                                          isCached: { _ in true }, failed: failed, capacity: 5)
        #expect(small.count == 5 && failed.isDisjoint(with: small))
    }

    @Test func motionLeadsWhileMovingAndStopsAfterIdle() {
        var motion = PanMotion()
        // 20 px per 60 Hz event: 1200 px/s (smoothed, so it settles over a few events).
        for k in 0..<20 { motion.sample(center: CGPoint(x: Double(k) * 20, y: 0), scale: 2, time: Double(k) / 60) }
        #expect(abs(motion.velocity.dx - 1200) < 1)
        let lead = motion.lead(at: 19.0 / 60, cap: CGSize(width: 10_000, height: 10_000))
        #expect(abs(lead.dx - 1200 * Tuning.vectorTileLookahead) < 1)
        #expect(motion.lead(at: 19.0 / 60 + Tuning.vectorPanIdle + 0.01, cap: CGSize(width: 1e4, height: 1e4)) == .zero)
        #expect(motion.lead(at: 19.0 / 60, cap: CGSize(width: 50, height: 50)).dx == 50)
        motion.momentum = true
        #expect(motion.lead(at: 19.0 / 60, cap: CGSize(width: 1e4, height: 1e4)).dx < lead.dx)
        // A zoom resets the speed.
        motion.sample(center: CGPoint(x: 400, y: 0), scale: 3, time: 20.0 / 60)
        #expect(motion.velocity == .zero)
    }

    /// More visible tiles than the cache holds: planning, drawing one tile at a time and evicting the least recently
    /// used must settle (covers drawn first used to be evicted and drawn again forever).
    @Test func smallCacheSettles() {
        let level = 8
        let visible = grid.visible(PixelRect(x: 7000, y: 12000, width: 5120, height: 2880))   // ~11×7 tiles
        let center = CGPoint(x: Double(visible.x + visible.width / 2), y: Double(visible.y + visible.height / 2))
        let capacity = 20
        var lru: [TileKey] = []   // most recent last; holds capacity + 2
        var draws = 0, settled = false
        for _ in 0..<500 {
            let wanted = VectorTilePlan.wanted(grid: grid, level: level, visible: visible, lead: .zero, center: center,
                                               isCached: { lru.contains($0) }, capacity: capacity)
            for key in wanted where lru.contains(key) { lru.removeAll { $0 == key }; lru.append(key) }
            guard let next = wanted.first(where: { !lru.contains($0) }) else { settled = true; break }
            lru.append(next)
            draws += 1
            if lru.count > capacity + 2 { lru.removeFirst() }
        }
        #expect(settled)
        #expect(draws <= capacity + 4)
    }

    @Test func coarseTilesStopAtTheBaseDrawingsSharpness() {
        // A 5120 px whole-document drawing: level-11 tiles (8192 px long) are sharper, 12 would not be.
        #expect(grid.coarsestSharperThan(baseLongSide: 5120) == 11)
        #expect(grid.coarsestSharperThan(baseLongSide: 8192) == 10)
        let visible = grid.visible(PixelRect(x: 7000, y: 12000, width: 2560, height: 1440))
        let wanted = VectorTilePlan.wanted(grid: grid, level: 9, visible: visible, lead: .zero, center: .zero,
                                           isCached: { _ in false }, capacity: 200, coarsest: 10)
        #expect(wanted.allSatisfy { $0.level <= 10 })
    }

    @Test func uvFollowsTheDrawnPixels() {
        // Right edge column at level 10: the read is not a whole number of output pixels; the uv says where the tile
        // lies in the drawing of whole pixels.
        let col = (grid.virtualSize.width - 1) / (1024 << 10)
        let key = TileKey(level: 10, col: col, row: 3)
        let (read, _) = grid.padded(key)
        let out = grid.outSize(read, level: 10)
        let uv = grid.uv(key, read: read, out: out)
        #expect(uv.maxX <= 1 && uv.minX > 0)
        #expect(abs(uv.width * Double(out.width) - Double(grid.core(key).width) / 1024) < 1e-9)
    }
}
