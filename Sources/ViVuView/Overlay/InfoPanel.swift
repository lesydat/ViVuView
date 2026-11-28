import AppKit
import MapKit
import SwiftUI
import ViVuCore

/// What the info panel shows (docs/UI_SPEC.md §9). Updated by the viewer controller.
@MainActor @Observable
final class InfoModel {
    var info: ImageInfo?
    var histogram: Histogram?
    var fileName = ""
    var zoom = ""
    var shownResolution = ""
    var detail = ""
    var position = ""
}

/// The panel content (SwiftUI): histogram, General, Camera, Location, Display; every value selectable.
struct InfoPanelView: View {
    let model: InfoModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let histogram = model.histogram {
                    HistogramView(histogram: histogram).frame(height: 80)
                }
                if let info = model.info {
                    section(String(localized: "info.section.general", defaultValue: "General")) {
                        row(String(localized: "info.name", defaultValue: "Name"), info.url.lastPathComponent)
                        folderRow(info.url)
                        row(String(localized: "info.kind", defaultValue: "Kind"), info.typeName)
                        row(String(localized: "info.dimensions", defaultValue: "Dimensions"), "\(info.pixelSize.width) × \(info.pixelSize.height) (\(String(format: "%.1f", info.megapixels)) MP)")
                        row(String(localized: "info.fileSize", defaultValue: "File size"), Format.bytes(info.fileSize))
                        if let dpi = info.dpi { row("DPI", "\(Int(dpi))") }
                        if let depth = info.bitDepth { row(String(localized: "info.bitDepth", defaultValue: "Bit depth"), "\(depth)") }
                        if let profile = info.profileName { row(String(localized: "info.colorProfile", defaultValue: "Color profile"), profile) }
                        if let taken = info.dateTaken { row(String(localized: "info.dateTaken", defaultValue: "Date taken"), taken.formatted(date: .abbreviated, time: .standard)) }
                        if let modified = info.dateModified { row(String(localized: "info.dateModified", defaultValue: "Date modified"), modified.formatted(date: .abbreviated, time: .standard)) }
                    }
                    if info.camera != nil || info.exposureSummary != nil {
                        section(String(localized: "info.section.camera", defaultValue: "Camera")) {
                            if let camera = info.camera { row(String(localized: "info.camera", defaultValue: "Camera"), camera) }
                            if let lens = info.lens { row(String(localized: "info.lens", defaultValue: "Lens"), lens) }
                            if let f = info.focalLength { row(String(localized: "info.focalLength", defaultValue: "Focal length"), "\(Self.trim(f)) mm") }
                            if let n = info.fNumber { row(String(localized: "info.aperture", defaultValue: "Aperture"), "ƒ/\(Self.trim(n))") }
                            if let t = info.exposureTime { row(String(localized: "info.shutterSpeed", defaultValue: "Shutter speed"), ImageInfo.shutter(t)) }
                            if let iso = info.iso { row("ISO", "\(iso)") }
                            if let bias = info.exposureBias { row(String(localized: "info.exposureBias", defaultValue: "Exposure bias"), String(format: "%+.1f EV", bias)) }
                            if let flash = info.flashFired { row("Flash", flash ? String(localized: "info.flash.yes", defaultValue: "Yes") : String(localized: "info.flash.no", defaultValue: "No")) }
                            if let wb = info.whiteBalanceAuto { row(String(localized: "info.whiteBalance", defaultValue: "White balance"), wb ? String(localized: "info.whiteBalance.auto", defaultValue: "Auto") : String(localized: "info.whiteBalance.manual", defaultValue: "Manual")) }
                        }
                    }
                    if let lat = info.latitude, let lon = info.longitude {
                        section(String(localized: "info.section.location", defaultValue: "Location")) {
                            LocationView(latitude: lat, longitude: lon).frame(height: 160).clipShape(RoundedRectangle(cornerRadius: 6))
                            row(String(localized: "info.coordinates", defaultValue: "Coordinates"), String(format: "%.5f, %.5f", lat, lon))
                        }
                    }
                } else {
                    Text(model.fileName.isEmpty ? String(localized: "info.noImage", defaultValue: "No image") : model.fileName)
                        .foregroundStyle(.secondary)
                }
                section(String(localized: "info.section.display", defaultValue: "Display")) {
                    if !model.position.isEmpty { row(String(localized: "info.position", defaultValue: "Position"), model.position) }
                    row(String(localized: "info.zoom", defaultValue: "Zoom"), model.zoom)
                    if !model.shownResolution.isEmpty { row(String(localized: "info.showing", defaultValue: "Showing"), model.shownResolution) }
                    if !model.detail.isEmpty { row(String(localized: "info.detail", defaultValue: "Detail"), model.detail) }
                    if let frames = model.info?.frameCount, frames > 1 { row(String(localized: "info.frames", defaultValue: "Frames"), "\(frames)") }
                }
            }
            .padding(14)
        }
        .font(.system(size: 11))
        .environment(\.colorScheme, .dark)
    }

    static func trim(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
            Text(value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func folderRow(_ url: URL) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(localized: "info.folder", defaultValue: "Folder")).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
            Button((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .buttonStyle(.link)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct HistogramView: View {
    let histogram: Histogram

    var body: some View {
        Canvas { context, size in
            let peak = Double(max(histogram.peak, 1))
            func path(_ bins: [UInt32]) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                for (i, v) in bins.enumerated() {
                    let x = Double(i) / 255 * size.width
                    p.addLine(to: CGPoint(x: x, y: size.height - min(1, Double(v) / peak) * size.height))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            context.blendMode = .plusLighter
            context.fill(path(histogram.red), with: .color(.red.opacity(0.55)))
            context.fill(path(histogram.green), with: .color(.green.opacity(0.55)))
            context.fill(path(histogram.blue), with: .color(.blue.opacity(0.6)))
            context.blendMode = .normal
            context.stroke(path(histogram.luma), with: .color(.white.opacity(0.7)), lineWidth: 1)
        }
        .background(Color.black.opacity(0.25))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

struct LocationView: View {
    let latitude: Double
    let longitude: Double

    var body: some View {
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 3000, longitudinalMeters: 3000))) {
            Marker("", coordinate: coordinate)
        }
        .onTapGesture {
            // A maps.apple.com link opens the Maps app; MKPlacemark is deprecated and its replacement needs macOS 26.
            if let url = URL(string: String(format: "https://maps.apple.com/?ll=%.6f,%.6f&q=%.6f,%.6f",
                                            latitude, longitude, latitude, longitude)) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

/// The info panel container: a child window glued to the viewer window's side (docs/UI_SPEC.md §9).
@MainActor
final class InfoPanelWindow: NSPanel {
    static let width: CGFloat = 280
    let model: InfoModel
    let host: NSView

    init(model: InfoModel) {
        self.model = model
        let hosting = NSHostingView(rootView: InfoPanelView(model: model))
        // The hidden title bar is not an inset: the content starts at the top as in a borderless panel.
        hosting.safeAreaRegions = []
        // Opaque with a shadow, like the viewer window: a non-opaque window with a shadow made WindowServer recompute
        // the shadow from its content all the time (about 300 ms of GPU per second against 110 without the panel,
        // docs/BENCH.md). The glass shows only what is inside its own window and turned black in an opaque one, so the
        // panel has the behind-window blur instead. A titled window with a hidden, transparent title bar gets the
        // system's rounded corners and shadow while staying opaque.
        host = OverlayBackground.make(content: hosting, glass: false)
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 400),
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isMovable = false
        isOpaque = true
        // Never seen: the blur covers the whole content. Any color with alpha < 1 would make the window non-opaque.
        backgroundColor = .black
        hasShadow = true
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        contentView = host
    }

    /// Key only while the user selects text in it (`becomesKeyOnlyIfNeeded`): selection and ⌘C need a key window.
    override var canBecomeKey: Bool { true }

    /// ⌘C copies the selected text (docs/UI_SPEC.md §9), ⌘A selects all of a value. There is no Edit menu and the
    /// main menu's ⌘C copies the picture, so the panel sends the edit actions to its own text first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if isKeyWindow, mods == .command, let action = Self.editAction(event.charactersIgnoringModifiers ?? ""),
           let responder = firstResponder, responder !== self, responder.responds(to: action) {
            NSApp.sendAction(action, to: responder, from: self)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// SwiftUI's selectable text selects on click but does not take first responder in a panel, so ⌘C would not
    /// reach it: the clicked text view is made first responder here.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let content = contentView,
           let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)),
           hit.responds(to: #selector(NSText.copy(_:))), hit !== firstResponder {
            makeFirstResponder(hit)
        }
        super.sendEvent(event)
    }

    private static func editAction(_ key: String) -> Selector? {
        switch key {
        case "c": #selector(NSText.copy(_:))
        case "a": #selector(NSText.selectAll(_:))
        default: nil
        }
    }

    /// Any other key belongs to the viewer: hand the keyboard back to it (arrows, Space, I…).
    override func keyDown(with event: NSEvent) {
        guard let parent else { super.keyDown(with: event); return }
        parent.makeKey()
        parent.firstResponder?.keyDown(with: event)
    }

    /// Space between the viewer window and the panel.
    static let gap: CGFloat = 8

    /// Places the panel next to `frame`: right side; left when only the left has room (the user put the window
    /// against the right edge); with no room on either side, over the right edge of the window, at the screen's
    /// right edge, rather than jumping across the screen.
    func place(beside frame: CGRect, on screen: NSScreen?) {
        let visible = screen?.visibleFrame ?? frame
        let height = max(360, frame.height)
        var x = frame.maxX + Self.gap
        if x + Self.width > visible.maxX {
            let left = frame.minX - Self.gap - Self.width
            x = left >= visible.minX ? left : visible.maxX - Self.width
        }
        x = min(max(x, visible.minX), visible.maxX - Self.width)
        let y = min(max(frame.maxY - height, visible.minY), visible.maxY - height)
        setFrame(CGRect(x: x, y: y, width: Self.width, height: min(height, visible.height)), display: true)
    }
}
