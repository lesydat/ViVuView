import AppKit
import ViVuCore

/// Draws SVG files with AppKit's own SVG support (NSImage, macOS 14+) for `VectorImage` in ViVuCore, and those
/// it cannot draw (CSS sheets, HTML labels) or draws too slowly (big files) with WebKit (`WebSVGRenderer`)
/// (docs/TECH_SPEC.md §4.5). Runs on decode threads: each call loads its own NSImage, nothing is shared.
enum SVGRasterizer {
    static func install() {
        VectorImage.install(VectorImage.Renderer(size: { url in
            if WebSVGRenderer.needsWebKit(url), let size = try webKit({ try WebSVGRenderer.size(url) }) { return size }
            return try load(url).size
        }, draw: { url, region, size in
            // CSS sheets, HTML labels, big files: WebKit; if it fails, CoreSVG's attempt is still better than nothing.
            if WebSVGRenderer.needsWebKit(url), let pixels = try webKit({ try WebSVGRenderer.draw(url, region: region, size) }) { return pixels }
            let image = try load(url)
            let pixels = PixelBuffer(width: size.width, height: size.height)
            guard let context = pixels.makeContext() else { throw DecodeError.corrupt(String(localized: "error.drawingContext", defaultValue: "could not create a drawing context")) }
            context.interpolationQuality = .high
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            // The whole document at the scale that makes `region` fill the pixels, placed so that only `region`
            // lands inside them (the bitmap clips the rest): still vectors, sharp at any zoom. y goes up here.
            let whole = NSSize(width: Double(size.width) / region.width, height: Double(size.height) / region.height)
            let rect = NSRect(x: -region.minX * whole.width, y: -(1 - region.maxY) * whole.height, width: whole.width, height: whole.height)
            // The SVG representation draws its vectors straight into the bitmap. NSImage itself first renders the whole
            // document at the drawn size into a cache of its own, then cuts it: a 2048 px tile at 1550% of a small file
            // took 1.2 s and the app grew to 7 GB; this way 14–19 ms (docs/TECH_SPEC.md §4.5).
            if let rep = image.bestRepresentation(for: rect, context: graphics, hints: nil) {
                rep.draw(in: rect)
            } else {
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            }
            NSGraphicsContext.restoreGraphicsState()
            return pixels
        }))
    }

    /// WebKit's result; nil when it failed (CoreSVG then tries), but a cancelled picture stays cancelled (CoreSVG
    /// takes a minute over files WebKit draws in a second).
    private static func webKit<T>(_ body: () throws -> T) throws -> T? {
        do { return try body() } catch DecodeError.cancelled { throw DecodeError.cancelled } catch { return nil }
    }

    private static func load(_ url: URL) throws -> NSImage {
        guard let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0, image.size.height > 0 else {
            throw DecodeError.unsupported
        }
        return image
    }
}
