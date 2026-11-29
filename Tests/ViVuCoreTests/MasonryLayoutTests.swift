import CoreGraphics
import Testing
@testable import ViVuCore

@Suite struct MasonryLayoutTests {
    @Test func columnsHaveEqualWidthAndFillTheView() {
        let layout = MasonryLayout(aspects: Array(repeating: 1.5, count: 10), width: 1000, columns: 4)
        // 4 columns of (1000 - 24 - 18) / 4 = 239.5
        #expect(layout.columns == 4)
        #expect(layout.columnWidth == 239.5)
        #expect(Set(layout.frames.map(\.width)) == [239.5])
        #expect(abs(layout.frames[3].maxX - (1000 - 12)) < 0.001)
    }

    @Test func eachImageGoesToTheShortestColumn() {
        // 2 columns of (230 - 24 - 6) / 2 = 100, heights: tall, wide, then shortest gets next.
        let layout = MasonryLayout(aspects: [0.5, 2, 2, 2], width: 230, columns: 2, gap: 6, margin: 12)
        #expect(layout.columns == 2)
        #expect(layout.columnOf == [0, 1, 1, 1])   // col 0 is tall (200), col 1 grows 50 + 6 per wide image
        let next = MasonryLayout(aspects: [0.5, 2, 2, 2, 2], width: 230, columns: 2, gap: 6, margin: 12)
        #expect(next.columnOf.last == 1)           // col1 = 3*(50+6)=168 < col0 206
    }

    @Test func heightsFollowAspectWithinLimits() {
        let layout = MasonryLayout(aspects: [1.0, 0.1, 10, 4.5, 0.25], width: 1000, columns: 3)
        let w = layout.columnWidth
        #expect(abs(Double(layout.frames[0].height) - w) < 1)
        #expect(abs(Double(layout.frames[1].height) - w * 5) < 1)      // very tall: capped at 5× (1:5)
        #expect(abs(Double(layout.frames[2].height) - w * 0.2) < 1)    // very wide: at least 0.2× (5:1)
        #expect(abs(Double(layout.frames[3].height) - w / 4.5) < 1)    // a 4.5:1 logo keeps its shape
        #expect(abs(Double(layout.frames[4].height) - w * 4) < 1)      // so does a 1:4 picture
    }

    @Test func settledCellsNeverMoveWhenMoreSizesArrive() {
        var aspects: [Double?] = [1.5, 0.66, 1.0, nil, 2.0, nil, 0.75, 1.2]
        let before = MasonryLayout(aspects: aspects, width: 900, columns: 4)
        #expect(before.settledCount == 3)
        aspects[3] = 0.5
        aspects[5] = 1.8
        let after = MasonryLayout(aspects: aspects, width: 900, columns: 4)
        #expect(after.settledCount == aspects.count)
        for i in 0..<before.settledCount {
            #expect(before.frames[i] == after.frames[i])
            #expect(before.columnOf[i] == after.columnOf[i])
        }
    }

    @Test func visibleRangeHitTestAndNeighbours() {
        let aspects: [Double?] = (0..<200).map { Double($0 % 5 + 1) / 3 }
        let layout = MasonryLayout(aspects: aspects, width: 1200, columns: 5)
        let shown = layout.visible(y0: 500, y1: 900)
        let brute = layout.frames.indices.filter { layout.frames[$0].maxY > 500 && layout.frames[$0].minY < 900 }
        #expect(shown == brute)
        let f = layout.frames[57]
        #expect(layout.index(at: CGPoint(x: f.midX, y: f.midY)) == 57)
        if let below = layout.neighbour(of: 57, up: false) {
            #expect(layout.columnOf[below] == layout.columnOf[57])
            #expect(layout.frames[below].minY > f.maxY)
        }
        #expect(layout.neighbour(of: layout.cellsInColumn[0][0], up: true) == nil)
    }

    @Test func revealScrollsOnlyWhenNeeded() {
        let layout = MasonryLayout(aspects: Array(repeating: 1.0, count: 100), width: 500, columns: 2)
        #expect(layout.scrollToReveal(0, scroll: 0, height: 600) == 0)
        let far = layout.scrollToReveal(99, scroll: 0, height: 600)
        #expect(far == layout.totalHeight - 600)
        #expect(layout.clampScroll(-50, height: 600) == 0)
    }

    @Test func captionAddsTheNameUnderEachPicture() {
        let plain = MasonryLayout(aspects: [1.5, 0.5, 2], width: 1000, columns: 4)
        let named = MasonryLayout(aspects: [1.5, 0.5, 2], width: 1000, columns: 4, caption: 20)
        for i in 0..<3 {
            #expect(named.imageFrame(i).height == plain.frames[i].height)
            #expect(named.frames[i].height == plain.frames[i].height + 20)
            #expect(named.captionFrame(i).minY == named.imageFrame(i).maxY)
            #expect(named.captionFrame(i).maxY == named.frames[i].maxY)
        }
        #expect(plain.imageFrame(0) == plain.frames[0])
    }

    @Test func columnCountStaysWhenTheWindowResizes() {
        for width in [400.0, 900, 2400] {
            let layout = MasonryLayout(aspects: [1, 1, 1, 1, 1, 1], width: width, columns: 5)
            #expect(layout.columns == 5)
            #expect(layout.columnWidth == MasonryLayout.columnWidth(columns: 5, width: width))
            #expect(abs(Double(layout.frames[4].maxX) - (width - 12)) < 0.001)
        }
    }
}
