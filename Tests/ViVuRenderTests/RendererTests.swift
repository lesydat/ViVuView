import CoreGraphics
import Metal
import Testing
import ViVuCore
@testable import ViVuRender

let hasMetal = MTLCreateSystemDefaultDevice() != nil

@Suite(.enabled(if: hasMetal, "needs a Metal device")) struct RendererTests {
    let renderer = try! Renderer()

    func close(_ a: (r: UInt8, g: UInt8, b: UInt8, a: UInt8), _ rgb: (Int, Int, Int), tolerance: Int = 3) -> Bool {
        abs(Int(a.r) - rgb.0) <= tolerance && abs(Int(a.g) - rgb.1) <= tolerance && abs(Int(a.b) - rgb.2) <= tolerance
    }

    @Test func createsDeviceAndQueue() {
        #expect(renderer.maxTextureSide >= 8192)
        #expect(MemoryLayout<QuadUniforms>.stride == 160)
    }

    @Test func missingDeviceThrows() {
        #expect(throws: RendererError.noMetalDevice) { try Renderer(device: nil) }
    }

    /// A texture drawn 1:1 over the whole target comes back unchanged.
    @Test func drawsTextureOneToOne() throws {
        let pattern = TestFixtures.orientationPattern()
        let texture = try renderer.makeTexture(pattern, mipmapped: false)
        let quad = Quad.placed(texture: texture, center: CGPoint(x: 150, y: 100), size: CGSize(width: 300, height: 200),
                               viewSize: CGSize(width: 300, height: 200), nearest: true)
        let out = try renderer.renderOffscreen([quad], size: PixelSize(width: 300, height: 200))
        for (x, y) in [(10, 10), (290, 10), (150, 190), (150, 100), (99, 79), (200, 0)] {
            let p = pattern.pixel(x: x, y: y)
            #expect(close(out.pixel(x: x, y: y), (Int(p.r), Int(p.g), Int(p.b)), tolerance: 1), "at \(x),\(y)")
        }
    }

    /// One clockwise quarter turn puts the stored top-left (red) block at the top-right.
    @Test func rotatesClockwise() throws {
        let texture = try renderer.makeTexture(TestFixtures.orientationPattern(), mipmapped: false)
        let view = CGSize(width: 200, height: 300)
        let quad = Quad.placed(texture: texture, center: CGPoint(x: 100, y: 150), size: CGSize(width: 300, height: 200),
                               rotation: .pi / 2, viewSize: view, nearest: true)
        let out = try renderer.renderOffscreen([quad], size: PixelSize(width: 200, height: 300))
        #expect(close(out.pixel(x: 190, y: 10), (220, 30, 30)), "red block should be top-right")
        #expect(close(out.pixel(x: 190, y: 290), (30, 200, 30)), "green block should be bottom-right")
        #expect(close(out.pixel(x: 10, y: 150), (30, 30, 220)), "blue band should be on the left")
    }

    @Test func roundedCornersAndBorder() throws {
        let quad = Quad.placed(texture: nil, center: CGPoint(x: 50, y: 50), size: CGSize(width: 100, height: 100),
                               viewSize: CGSize(width: 100, height: 100), color: SIMD4(1, 0, 0, 1), cornerRadius: 20,
                               borderWidth: 4, borderColor: SIMD4(1, 1, 1, 1))
        let out = try renderer.renderOffscreen([quad], size: PixelSize(width: 100, height: 100))
        #expect(close(out.pixel(x: 1, y: 1), (0, 0, 0)), "corner outside the radius stays background")
        #expect(close(out.pixel(x: 50, y: 50), (255, 0, 0)), "inside is the fill")
        #expect(close(out.pixel(x: 50, y: 1), (255, 255, 255), tolerance: 30), "edge is the border")
    }

    @Test func fadesWithAlpha() throws {
        let quad = Quad.placed(texture: nil, center: CGPoint(x: 5, y: 5), size: CGSize(width: 10, height: 10),
                               viewSize: CGSize(width: 10, height: 10), color: SIMD4(0.5, 0.5, 0.5, 0.5))
        let out = try renderer.renderOffscreen([quad], size: PixelSize(width: 10, height: 10))
        #expect(close(out.pixel(x: 5, y: 5), (128, 128, 128), tolerance: 2))
    }
}

@Suite(.enabled(if: hasMetal, "needs a Metal device")) struct TileRenderTests {
    let renderer = try! Renderer()

    /// An image drawn from 512 tiles (with their 1-pixel borders) must match the same image drawn as one
    /// texture: no gaps, no seams, no one-pixel shifts at tile edges.
    @Test(arguments: [(1.0, 0), (0.5, 1), (1.7, 0), (1.0, 1)])
    func tilesMatchASingleTexture(scale: Double, turns: Int) throws {
        let image = ImageWriter.pattern(size: PixelSize(width: 1500, height: 1100), seed: 9)
        let source = try RAMPyramidSource(pixels: image, meta: ImageMeta(storedSize: image.size, uti: "public.png"),
                                          smallestLongSide: 256)
        let view = CGSize(width: 900, height: 700)
        let vp = Viewport(scale: scale, center: CGPoint(x: 760, y: 530), quarterTurns: turns)
        let level = TilePlanner.level(scale: scale, maxLevel: source.maxLevel)
        let visible = TilePlanner.visibleRect(viewport: vp, view: view, imageSize: image.size)
        var tiles: [(TileKey, TileTexture)] = []
        for key in TilePlanner.tiles(level: level, visible: visible, imageSize: image.size, center: .zero) {
            let (read, uv) = TilePlanner.paddedRead(of: key, imageSize: image.size)
            let pixels = try source.read(rect: read, level: level)
            tiles.append((key, TileTexture(texture: try renderer.makeTexture(pixels, mipmapped: false), uv: uv)))
        }
        let tiled = try renderer.renderOffscreen(TileLayer.quads(tiles, imageSize: image.size, viewport: vp, viewSize: view),
                                                 size: PixelSize(width: 900, height: 700))
        // Reference: the level picture as one texture.
        let whole = try source.read(rect: PixelRect(size: image.size), level: level)
        let single = Quad.placed(texture: try renderer.makeTexture(whole, mipmapped: false),
                                 center: vp.viewPoint(CGPoint(x: 750, y: 550), view: view),
                                 size: CGSize(width: 1500 * scale, height: 1100 * scale),
                                 rotation: Double(turns) * .pi / 2, viewSize: view)
        let reference = try renderer.renderOffscreen([single], size: PixelSize(width: 900, height: 700))
        var worst = 0
        for y in stride(from: 2, to: 698, by: 3) {
            for x in stride(from: 2, to: 898, by: 3) {
                let a = tiled.pixel(x: x, y: y), b = reference.pixel(x: x, y: y)
                worst = max(worst, abs(Int(a.r) - Int(b.r)), abs(Int(a.g) - Int(b.g)), abs(Int(a.b) - Int(b.b)))
            }
        }
        #expect(worst <= 8, "largest channel difference \(worst)")
    }
}

/// On the device pixel grid every image pixel lands on whole device pixels unchanged (docs/UI_SPEC.md §3).
@Suite(.enabled(if: hasMetal, "needs a Metal device")) struct PixelGridTests {
    let renderer = try! Renderer()

    /// Every pixel different from its neighbours, so any blending shows.
    func noise(_ size: PixelSize) -> PixelBuffer {
        let buffer = PixelBuffer(width: size.width, height: size.height)
        for y in 0..<size.height {
            let row = buffer.data.advanced(by: y * buffer.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<size.width {
                let h = UInt32(truncatingIfNeeded: (x &* 73_856_093) ^ (y &* 19_349_663))
                row[x * 4] = UInt8(truncatingIfNeeded: h)
                row[x * 4 + 1] = UInt8(truncatingIfNeeded: h >> 8)
                row[x * 4 + 2] = UInt8(truncatingIfNeeded: h >> 16)
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }

    /// Largest channel difference between the drawing and the image pixel under each device pixel's center.
    func worst(scale: Double, turns: Int, grid: Bool) throws -> Int {
        let size = PixelSize(width: 301, height: 207)
        let image = noise(size)
        let view = CGSize(width: 640, height: 480)
        // A center that puts the picture off the grid, and a scale a hair off whole (as unit scales come out).
        var vp = Viewport(scale: scale * 1.0004, center: CGPoint(x: 150.37, y: 103.81), quarterTurns: turns)
        if grid { vp = try #require(vp.onPixelGrid(image: size, view: view)) }
        let texture = try renderer.makeTexture(image, mipmapped: true)
        let quad = Quad.placed(texture: texture, center: vp.viewPoint(CGPoint(x: 150.5, y: 103.5), view: view),
                               size: CGSize(width: 301 * vp.scale, height: 207 * vp.scale),
                               rotation: Double(turns) * .pi / 2, viewSize: view,
                               nearest: TileLayer.nearest(vp.scale, pixelGrid: grid))
        let out = try renderer.renderOffscreen([quad], size: PixelSize(width: 640, height: 480))
        var worst = 0
        for y in 0..<480 {
            for x in 0..<640 {
                let p = vp.imagePoint(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5), view: view)
                let ix = Int(p.x.rounded(.down)), iy = Int(p.y.rounded(.down))
                // Skip the picture's outer ring: its edge pixels meet the background.
                guard ix >= 1, iy >= 1, ix < size.width - 1, iy < size.height - 1 else { continue }
                let a = out.pixel(x: x, y: y), b = image.pixel(x: ix, y: iy)
                worst = max(worst, abs(Int(a.r) - Int(b.r)), abs(Int(a.g) - Int(b.g)), abs(Int(a.b) - Int(b.b)))
            }
        }
        return worst
    }

    @Test(arguments: [(1.0, 0), (1.0, 1), (2.0, 0), (2.0, 3), (3.0, 2)])
    func copiesPixelsOnTheGrid(scale: Double, turns: Int) throws {
        #expect(try worst(scale: scale, turns: turns, grid: true) <= 1)
    }

    /// The way it was drawn before: off the grid, bilinear, the pixels blend with their neighbours.
    @Test func blendsOffTheGrid() throws {
        #expect(try worst(scale: 1, turns: 0, grid: false) > 40)
    }

    @Test func notOnTheGridAtOddScales() {
        let vp = Viewport(scale: 4.0 / 3, center: CGPoint(x: 10, y: 10))
        #expect(vp.onPixelGrid(image: PixelSize(width: 20, height: 20), view: CGSize(width: 100, height: 100)) == nil)
        #expect(Viewport(scale: 0.5, center: .zero).onPixelGrid(image: PixelSize(width: 20, height: 20),
                                                                   view: CGSize(width: 100, height: 100)) == nil)
    }
}
