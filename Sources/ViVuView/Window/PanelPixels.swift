import AppKit
import ViVuCore

/// Panel pixels per device pixel of a screen (docs/UI_SPEC.md §3): on a 4K panel set to "looks like 2560×1440",
/// macOS draws 5120×2880 device pixels and shrinks them to the panel's 3840×2160, so Pixel mode's 100% has to be
/// 4/3 device pixels per image pixel to show one image pixel per panel pixel.
@MainActor
enum PanelPixels {
    private static var cache: [CGDirectDisplayID: Double] = [:]

    static func ratio(for screen: NSScreen?) -> Double {
        guard let screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return 1 }
        if let known = cache[id] { return known }
        let ratio = measure(id)
        cache[id] = ratio
        return ratio
    }

    /// The display's mode changed (another "looks like" size, a screen plugged in).
    static func invalidate() { cache.removeAll() }

    /// The panel's size is that of its native mode; the largest one, as a panel can list several (60 Hz, 50 Hz…).
    private static func measure(_ id: CGDirectDisplayID) -> Double {
        guard let current = CGDisplayCopyDisplayMode(id) else { return 1 }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
        let nativeFlag: UInt32 = 0x0200_0000   // kDisplayModeNativeFlag (IOKit/IOGraphicsTypes.h)
        let native = modes.filter { $0.ioFlags & nativeFlag != 0 }.max { $0.pixelWidth < $1.pixelWidth }
        return RenderUnit.panelRatio(
            drawn: CGSize(width: current.pixelWidth, height: current.pixelHeight),
            panel: native.map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) })
    }
}
