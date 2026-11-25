import AppKit

/// The translucent background behind the picture (docs/UI_SPEC.md §10): a blur of the windows behind the viewer,
/// a dark blur and a light one cross-faded by brightness, under a gray fill whose alpha is the opacity
/// (0 = only the blur, 1 = a solid gray). Only the blurs a value needs are kept on screen: each behind-window
/// blur costs WindowServer GPU time.
@MainActor
final class Backdrop: NSView {
    private let dark = Backdrop.blur(material: .hudWindow, appearance: .darkAqua)
    private let light = Backdrop.blur(material: .fullScreenUI, appearance: .aqua)
    private let fill = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill.wantsLayer = true
        for view in [dark, light, fill] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        apply(brightness: 0, opacity: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Both 0…1 (Settings.backdropBrightness, Settings.backdropOpacity).
    func apply(brightness: Double, opacity: Double) {
        let b = min(max(brightness, 0), 1), o = min(max(opacity, 0), 1)
        dark.isHidden = b >= 1 || o >= 1
        light.isHidden = b <= 0 || o >= 1
        light.alphaValue = b
        fill.layer?.backgroundColor = NSColor(displayP3Red: b, green: b, blue: b, alpha: o).cgColor
    }

    /// The color standing in for the backdrop in window snapshots, which blurs do not render into.
    static func standIn(brightness: Double, opacity: Double) -> SIMD3<Double> {
        let blur = 0.25 + (0.85 - 0.25) * brightness
        let gray = blur + (brightness - blur) * opacity
        return SIMD3(repeating: gray)
    }

    private static func blur(material: NSVisualEffectView.Material, appearance: NSAppearance.Name) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = material
        view.state = .active
        view.appearance = NSAppearance(named: appearance)
        return view
    }
}
