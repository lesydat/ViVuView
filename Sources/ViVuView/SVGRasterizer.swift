import AppKit
import ViVuCore

/// Draws SVG files with AppKit's own SVG support (NSImage, macOS 14+) for `VectorImage` in ViVuCore, and those
/// it cannot draw (CSS sheets, HTML labels) with WebKit (`WebSVGRenderer`) (docs/TECH_SPEC.md §4.5). Runs on decode threads: each call loads its own NSImage, nothing is shared.
enum SVGRasterizer {
    static func install() {
        VectorImage.install(VectorImage.Renderer(size: { url in
            if WebSVGRenderer.needsWebKit(url), let size = try? WebSVGRenderer.size(url) { return size }
            return try load(url).size
        }, draw: { url, size in
            // CSS sheets and HTML labels: WebKit; if it fails, CoreSVG's attempt is still better than nothing.
            if WebSVGRenderer.needsWebKit(url), let pixels = try? WebSVGRenderer.draw(url, size) { return pixels }
            let image = try load(url)
            let pixels = PixelBuffer(width: size.width, height: size.height)
            guard let context = pixels.makeContext() else { throw DecodeError.corrupt(String(localized: "error.drawingContext", defaultValue: "could not create a drawing context")) }
            context.interpolationQuality = .high
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            image.draw(in: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            return pixels
        }))
    }

    private static func load(_ url: URL) throws -> NSImage {
        guard let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0, image.size.height > 0 else {
            throw DecodeError.unsupported
        }
        return image
    }
}
