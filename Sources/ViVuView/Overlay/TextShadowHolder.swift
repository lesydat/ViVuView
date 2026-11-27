import AppKit
import ViVuCore

/// Holds the text and symbols of a bar (title bar, status bar, zoom badge) and gives all of them a soft dark
/// halo, so white text stays readable over any picture, also one that is light on one side and dark on the
/// other (docs/UI_SPEC.md §2.2). One layer shadow for the whole content, rasterized: the halo is drawn again
/// only when the text changes, not on every frame of the picture under it. The lighter the bars (Settings →
/// darkness), the stronger the halo: at 0% the glass over a white picture is almost white itself.
@MainActor
final class TextShadowHolder: NSView {
    private static let made = NSHashTable<TextShadowHolder>.weakObjects()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.shouldRasterize = true
        updateScale()
        style(tint: OverlayBackground.look.tint)
        Self.made.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Restyles every halo on screen for the bars' new darkness (0…1).
    static func apply(tint: Double) {
        for holder in made.allObjects { holder.style(tint: tint) }
    }

    /// Halo strength for a darkness: strongest with no dark layer, weakest at the setting's top (80%).
    static func halo(tint: Double) -> (opacity: Double, radius: Double) {
        let t = min(max(tint / 0.8, 0), 1)
        return (Tuning.barTextShadowOpacityLight + (Tuning.barTextShadowOpacityDark - Tuning.barTextShadowOpacityLight) * t,
                Tuning.barTextShadowRadiusLight + (Tuning.barTextShadowRadiusDark - Tuning.barTextShadowRadiusLight) * t)
    }

    private var opacity = 1.0

    /// One shadow at full alpha was still too faint over a white picture at 0% darkness: each text or symbol view
    /// gets a tight shadow of its own, and the holder a wider one over them, which darkens the edge twice.
    private func style(tint: Double) {
        let (opacity, radius) = Self.halo(tint: tint)
        self.opacity = opacity
        shadow = Self.shadow(opacity: opacity, radius: radius)
        for view in subviews { view.shadow = Self.shadow(opacity: opacity, radius: Tuning.barTextShadowInnerRadius) }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        subview.shadow = Self.shadow(opacity: opacity, radius: Tuning.barTextShadowInnerRadius)
    }

    private static func shadow(opacity: Double, radius: Double) -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: opacity)
        shadow.shadowBlurRadius = radius
        shadow.shadowOffset = .zero
        return shadow
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        layer?.rasterizationScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }
}
