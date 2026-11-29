import AppKit

/// Main menu built in code. Every command also gets a menu item as its milestone lands
/// (docs/UI_SPEC.md §6: "mọi lệnh cũng có trong menu chính").
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "menu.about", defaultValue: "About ViVuView"),
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "menu.settings", defaultValue: "Settings…"), action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "menu.hide", defaultValue: "Hide ViVuView"),
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "menu.quit", defaultValue: "Quit ViVuView"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: appMenu, title: "ViVuView")

        let fileMenu = NSMenu(title: String(localized: "menu.file", defaultValue: "File"))
        fileMenu.addItem(withTitle: String(localized: "menu.open", defaultValue: "Open…"), action: #selector(AppDelegate.openDocument(_:)), keyEquivalent: "o")
        let recent = NSMenuItem(title: String(localized: "menu.openRecent", defaultValue: "Open Recent"), action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: recent.title)
        recentMenu.addItem(withTitle: String(localized: "menu.clearRecent", defaultValue: "Clear Menu"),
                           action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        recent.submenu = recentMenu
        fileMenu.addItem(recent)
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: String(localized: "menu.close", defaultValue: "Close"),
                         action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu: fileMenu, title: fileMenu.title)

        let viewMenu = ViewerMenu(title: String(localized: "menu.view", defaultValue: "View"))
        viewMenu.addCommands([.zoomIn, .zoomOut, .actualSize, .fit])
        viewMenu.addItem(.separator())
        viewMenu.addCommands([.rotateLeft, .rotateRight, .toggleStretch])
        viewMenu.addItem(.separator())
        viewMenu.addCommands([.togglePlayback, .previousFrame, .nextFrame])
        viewMenu.addItem(.separator())
        viewMenu.addCommands([.toggleInfo, .toggleFilmstrip, .toggleGallery])
        viewMenu.addCommands([.filter, .clearFilter])
        viewMenu.addItem(.separator())
        viewMenu.addCommands([.toggleFullScreen])
        main.addItem(submenu: viewMenu, title: viewMenu.title)

        let goMenu = ViewerMenu(title: String(localized: "menu.go", defaultValue: "Go"))
        goMenu.addCommands([.next, .previous, .first, .last])
        goMenu.addItem(.separator())
        goMenu.addCommands([.revealInFinder, .copyImage, .copyPath, .moveToTrash])
        main.addItem(submenu: goMenu, title: goMenu.title)

        let windowMenu = ViewerMenu(title: String(localized: "menu.window", defaultValue: "Window"))
        windowMenu.addCommands([.followImageSize])
        windowMenu.addItem(withTitle: String(localized: "menu.minimize", defaultValue: "Minimize"),
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(submenu: windowMenu, title: windowMenu.title)
        NSApplication.shared.windowsMenu = windowMenu

        let helpMenu = NSMenu(title: String(localized: "menu.help", defaultValue: "Help"))
        helpMenu.addItem(withTitle: MenuCommand.of(.showShortcuts).title, action: #selector(AppDelegate.showShortcuts(_:)),
                         keyEquivalent: "/")
        main.addItem(submenu: helpMenu, title: helpMenu.title)
        NSApplication.shared.helpMenu = helpMenu

        return main
    }
}

/// One entry per command for the main menu and the right-click menu (docs/UI_SPEC.md §5, §6): the title, and
/// the shortcut shown on the right. Shortcuts without ⌘/⌃/⌥ (`[`, `T`, Home…) are only shown: the key itself
/// is handled by KeyBindings (see `ViewerMenu`).
struct MenuCommand {
    let title: String
    let key: String
    let modifiers: NSEvent.ModifierFlags

    @MainActor
    static func of(_ command: Command) -> MenuCommand {
        func key(_ scalar: Int) -> String { String(UnicodeScalar(UInt16(scalar))!) }
        switch command {
        case .zoomIn: return .init(title: String(localized: "menu.zoomIn", defaultValue: "Zoom In"), key: "+", modifiers: .command)
        case .zoomOut: return .init(title: String(localized: "menu.zoomOut", defaultValue: "Zoom Out"), key: "-", modifiers: .command)
        case .actualSize: return .init(title: String(localized: "menu.actualSize", defaultValue: "Actual Size"), key: "0", modifiers: .command)
        case .fit: return .init(title: String(localized: "menu.fit", defaultValue: "Fit to Window"), key: "9", modifiers: .command)
        case .rotateLeft: return .init(title: String(localized: "menu.rotateLeft", defaultValue: "Rotate Left"), key: "[", modifiers: [])
        case .rotateRight: return .init(title: String(localized: "menu.rotateRight", defaultValue: "Rotate Right"), key: "]", modifiers: [])
        case .toggleInfo: return .init(title: String(localized: "menu.info", defaultValue: "Info"), key: "i", modifiers: .command)
        case .toggleFilmstrip: return .init(title: String(localized: "menu.filmstrip", defaultValue: "Filmstrip"), key: "t", modifiers: [])
        case .toggleGallery: return .init(title: String(localized: "menu.gallery", defaultValue: "Gallery"), key: "g", modifiers: [])
        case .toggleFullScreen: return .init(title: String(localized: "menu.fullScreen", defaultValue: "Full Screen"), key: "f", modifiers: [.command, .control])
        case .next: return .init(title: String(localized: "menu.next", defaultValue: "Next Image"), key: key(NSRightArrowFunctionKey), modifiers: .command)
        case .previous: return .init(title: String(localized: "menu.previous", defaultValue: "Previous Image"), key: key(NSLeftArrowFunctionKey), modifiers: .command)
        case .first: return .init(title: String(localized: "menu.first", defaultValue: "First Image"), key: key(NSHomeFunctionKey), modifiers: [])
        case .last: return .init(title: String(localized: "menu.last", defaultValue: "Last Image"), key: key(NSEndFunctionKey), modifiers: [])
        case .revealInFinder: return .init(title: String(localized: "menu.revealInFinder", defaultValue: "Show in Finder"), key: "r", modifiers: [.command, .shift])
        case .copyImage: return .init(title: String(localized: "menu.copyImage", defaultValue: "Copy Image"), key: "c", modifiers: .command)
        case .copyPath: return .init(title: String(localized: "menu.copyPath", defaultValue: "Copy Path"), key: "c", modifiers: [.command, .shift])
        case .moveToTrash: return .init(title: String(localized: "menu.moveToTrash", defaultValue: "Move to Trash"), key: key(NSBackspaceCharacter), modifiers: .command)
        case .followImageSize: return .init(title: String(localized: "menu.followImageSize", defaultValue: "Follow Image Size"), key: "", modifiers: [])
        case .togglePlayback: return .init(title: String(localized: "menu.playPause", defaultValue: "Play / Pause"), key: " ", modifiers: [])
        case .previousFrame: return .init(title: String(localized: "menu.previousFrame", defaultValue: "Previous frame"), key: ",", modifiers: [])
        case .nextFrame: return .init(title: String(localized: "menu.nextFrame", defaultValue: "Next frame"), key: ".", modifiers: [])
        case .toggleStretch: return .init(title: String(localized: "menu.stretch", defaultValue: "Stretch contrast"), key: "e", modifiers: [])
        case .showShortcuts: return .init(title: String(localized: "menu.shortcuts", defaultValue: "Keyboard Shortcuts"), key: "/", modifiers: .command)
        case .quit: return .init(title: String(localized: "menu.quit", defaultValue: "Quit ViVuView"), key: "q", modifiers: .command)
        case .escape: return .init(title: String(localized: "menu.escape", defaultValue: "Close Gallery, full screen, window"), key: "", modifiers: [])
        case .filter: return .init(title: String(localized: "menu.filter", defaultValue: "Filter by Name…"), key: "f", modifiers: .command)
        case .clearFilter: return .init(title: String(localized: "menu.clearFilter", defaultValue: "Clear Filter"), key: "f", modifiers: [.command, .shift])
        case .panLeft, .panRight, .panUp, .panDown:
            return .init(title: String(localized: "menu.pan", defaultValue: "Move image"), key: "", modifiers: [])
        }
    }
}

/// Main-menu submenu whose plain-key shortcuts are display only, so `T`, `[`, Home… keep reaching the viewer
/// (and the gallery's type-to-select) through KeyBindings instead of being taken by the menu.
final class ViewerMenu: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
extension NSMenu {
    @discardableResult
    func addCommand(_ command: Command, target: AnyObject? = nil) -> NSMenuItem {
        let entry = MenuCommand.of(command)
        let item = NSMenuItem(title: entry.title, action: #selector(ViewerContentView.performMenuCommand(_:)),
                              keyEquivalent: entry.key)
        item.keyEquivalentModifierMask = entry.modifiers
        item.representedObject = command.rawValue
        item.target = target
        addItem(item)
        return item
    }

    func addCommands(_ commands: [Command], target: AnyObject? = nil) {
        for command in commands { addCommand(command, target: target) }
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}
