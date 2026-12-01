import AppKit
import UniformTypeIdentifiers
import ViVuCore

/// Right-click menu on the picture and on filmstrip thumbnails (docs/UI_SPEC.md §5, §7).
extension ViewerController {
    /// Shortcuts appear on the right of each item (`MenuCommand`); the menu itself is the system's (Liquid
    /// Glass on macOS 26+).
    func contextMenu() -> NSMenu? {
        guard !galleryOpen, let url = currentURL else { return nil }
        let menu = NSMenu()
        let openWith = NSMenuItem(title: String(localized: "contextMenu.openWith", defaultValue: "Open With"), action: nil, keyEquivalent: "")
        openWith.submenu = openWithMenu(for: url)
        menu.addItem(openWith)
        menu.addCommand(.revealInFinder, target: content)
        menu.addItem(NSSharingServicePicker(items: [url as NSURL]).standardShareMenuItem)
        menu.addItem(.separator())
        menu.addCommands([.copyImage, .copyPath], target: content)
        menu.addItem(.separator())
        menu.addCommands([.zoomIn, .zoomOut, .actualSize, .fit, .rotateLeft, .rotateRight], target: content)
        if meta?.isAnimated == true { menu.addCommand(.togglePlayback, target: content) }
        menu.addItem(.separator())
        // Ticks come from `menuState(for:)`, like the main menu's.
        menu.addCommands([.toggleInfo, .toggleFilmstrip, .toggleGallery, .toggleFullScreen], target: content)
        if !isFullScreen {
            // The main menu's title is short because it sits under Window; here it has to name the window.
            menu.addCommand(.followImageSize, target: content).title =
                String(localized: "contextMenu.followImageSize", defaultValue: "Window Follows Image Size")
        }
        if nav.filter.isActive { menu.addCommand(.clearFilter, target: content) }
        menu.addItem(.separator())
        menu.addCommand(.moveToTrash, target: content)
        menu.addItem(.separator())
        menu.addCommand(.showShortcuts, target: content)
        return menu
    }

    /// Apps that open this kind of file, the system default first; from the type only (no file access here).
    private func openWithMenu(for url: URL) -> NSMenu {
        let menu = NSMenu()
        let type = UTType(filenameExtension: url.pathExtension) ?? .image
        let ours = Bundle.main.bundleURL.standardizedFileURL
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: type)
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: type).filter { $0.standardizedFileURL != ours }
        if let preferred, let i = apps.firstIndex(of: preferred) { apps.insert(apps.remove(at: i), at: 0) }
        for app in apps {
            let name = app.deletingPathExtension().lastPathComponent
            let title = app == preferred ? String(localized: "contextMenu.defaultApp", defaultValue: "\(name) (default)") : name
            let item = NSMenuItem(title: title, action: #selector(ViewerContentView.openWithApp(_:)), keyEquivalent: "")
            item.representedObject = app
            item.target = content
            menu.addItem(item)
            if app == preferred && apps.count > 1 { menu.addItem(.separator()) }
        }
        if !apps.isEmpty { menu.addItem(.separator()) }
        let other = NSMenuItem(title: String(localized: "contextMenu.otherApp", defaultValue: "Other…"), action: #selector(ViewerContentView.openWithApp(_:)),
                               keyEquivalent: "")
        other.target = content
        menu.addItem(other)
        return menu
    }

    /// Whether a command can run now and whether its menu item shows a tick (main menu and right-click menu).
    func menuState(for command: Command) -> (enabled: Bool, on: Bool) {
        let hasImage = currentURL != nil && (meta != nil || lastError != nil)
        if galleryOpen {
            switch command {
            case .next, .previous, .first, .last: return (gallery.entries.count > 1, false)
            case .toggleGallery: return (true, true)
            case .filter: return (true, false)
            case .clearFilter: return (gallery.filterShown, false)
            case .zoomIn, .zoomOut, .escape, .showShortcuts, .quit: return (true, false)
            case .toggleFullScreen: return (true, isFullScreen)
            case .toggleInfo: return (true, infoShown)
            default: return (false, false)
            }
        }
        switch command {
        case .next, .previous, .first, .last: return (nav.entries.count > 1, false)
        case .zoomIn, .zoomOut, .actualSize, .fit, .rotateLeft, .rotateRight,
             .panLeft, .panRight, .panUp, .panDown: return (meta != nil, false)
        case .copyImage, .copyPath, .revealInFinder, .moveToTrash: return (hasImage, false)
        case .toggleInfo: return (true, infoShown)
        case .toggleFilmstrip: return (!nav.entries.isEmpty, filmstripVisible)
        case .toggleGallery: return (!nav.entries.isEmpty, false)
        case .toggleFullScreen: return (true, isFullScreen)
        case .followImageSize: return (meta != nil && !isFullScreen, !fixedFrame)
        case .toggleStretch:
            let tiff = tiffSource.flatMap { $0.stretchRange != nil ? $0 : nil }
            return (tiff != nil, tiff?.stretchEnabled ?? false)
        case .togglePlayback: return (isAnimating, isAnimating && animation.playing)
        case .previousFrame, .nextFrame: return (isAnimating, false)
        case .showShortcuts, .escape, .quit: return (true, false)
        case .filter: return (nav.all.count > 1, false)
        case .clearFilter: return (nav.filter.isActive, false)
        }
    }

    /// `app` nil asks the user to choose one.
    func openCurrent(with app: URL?) {
        guard let url = currentURL else { return }
        guard let app else {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.application]
            panel.prompt = String(localized: "contextMenu.openWith", defaultValue: "Open With")
            panel.beginSheetModal(for: window) { [weak self] response in
                MainActor.assumeIsolated {
                    guard response == .OK, let chosen = panel.url else { return }
                    self?.openCurrent(with: chosen)
                }
            }
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
