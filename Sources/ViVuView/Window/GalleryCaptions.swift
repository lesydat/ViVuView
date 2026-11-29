import AppKit
import CoreText
import Metal
import ViVuCore
import ViVuRender

/// File names under the gallery cells (docs/UI_SPEC.md §8), Google Images style: one centered line, 13pt, cut in the
/// middle so the number and the extension stay. Drawn with Core Text into white-on-clear textures as wide as the column
/// that the scene tints (white, dark on a light background); kept in RAM for the names on screen.
@MainActor
final class GalleryCaptions {
    static let fontSize: CGFloat = 13
    /// Height of the drawn line, points (the caption row is `Tuning.galleryCaptionHeight`, the gap above included).
    static let lineHeight: CGFloat = 17

    private struct Key: Hashable {
        let name: String
        let widthPx: Int
        let scale: Double
    }

    private let renderer: Renderer
    private var cache: [Key: MTLTexture] = [:]

    init(renderer: Renderer) { self.renderer = renderer }

    /// The name drawn for a caption `width` points wide at `scale` pixels per point.
    func texture(for name: String, width: Double, scale: Double) -> MTLTexture? {
        let key = Key(name: name, widthPx: Int(width * scale), scale: scale)
        if let texture = cache[key] { return texture }
        // Names of cells long scrolled away, or of an older cell size: dropped together, rebuilt when seen again.
        if cache.count > 1500 { cache.removeAll() }
        guard let texture = draw(name, widthPx: key.widthPx, scale: scale) else { return nil }
        cache[key] = texture
        return texture
    }

    func removeAll() { cache.removeAll() }

    private func draw(_ name: String, widthPx: Int, scale: Double) -> MTLTexture? {
        let heightPx = Int((Self.lineHeight * scale).rounded(.up))
        guard widthPx > 0, heightPx > 0 else { return nil }
        let font = NSFont.systemFont(ofSize: Self.fontSize * scale)
        let text = NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: NSColor.white])
        let line = CTLineCreateWithAttributedString(text)
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: NSColor.white]))
        // A little room on both sides, so a long name does not touch the selection ring.
        let fitted = CTLineCreateTruncatedLine(line, max(1, Double(widthPx) - 8 * scale), .middle, ellipsis) ?? line
        let buffer = PixelBuffer(width: widthPx, height: heightPx)
        guard let context = buffer.makeContext() else { return nil }
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let lineWidth = CTLineGetTypographicBounds(fitted, &ascent, &descent, &leading)
        context.textMatrix = .identity
        // Centered in the box, on a whole pixel.
        context.textPosition = CGPoint(x: max(0, (CGFloat(widthPx) - lineWidth) / 2).rounded(),
                                       y: ((CGFloat(heightPx) - ascent - descent) / 2 + descent).rounded())
        CTLineDraw(fitted, context)
        return try? renderer.makeTexture(buffer, mipmapped: false)
    }
}
