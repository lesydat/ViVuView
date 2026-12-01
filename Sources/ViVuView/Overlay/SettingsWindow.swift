import AppKit
import SwiftUI
import ViVuCore

/// Settings window (⌘,), docs/UI_SPEC.md §10: the standard macOS preferences layout — a toolbar of icons on
/// top, one grouped form per tab, the window resizing to each tab. Every change applies at once.
@MainActor
final class SettingsWindowController: NSWindowController {
    let associations: FileAssociations
    private let tabs: SettingsTabController

    init(settings: Settings) {
        associations = FileAssociations()
        tabs = SettingsTabController()
        for tab in SettingsTab.allCases {
            let host = NSHostingController(rootView: SettingsPane(tab: tab, settings: settings, associations: associations))
            // The window takes each tab's size from its form's height (`SettingsTabController.fitWindow`).
            host.sizingOptions = []
            host.title = tab.title
            let item = NSTabViewItem(viewController: host)
            item.identifier = tab.rawValue
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            tabs.addTabViewItem(item)
        }
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = [.allowUserInteraction]
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        super.init(window: window)
        tabs.fitWindow(animated: false)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(tab: SettingsTab? = nil) {
        if let tab, let index = SettingsTab.allCases.firstIndex(of: tab) { tabs.selectedTabViewItemIndex = index }
        associations.refresh()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Resizes the window to the selected tab's form, keeping its top edge where it is.
@MainActor
final class SettingsTabController: NSTabViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        switching = true
        super.tabView(tabView, willSelect: tabViewItem)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        switching = false
        fitWindow(animated: view.window?.isVisible == true)
    }

    /// A tab is being swapped in. Its form is first laid out in the previous tab's window, a few points off its own
    /// height, and AppKit puts the window frame back once the swap is done: a fit then only adds a resize animation
    /// (three in a row made every switch drag). The window is fitted once, after the swap.
    private var switching = false
    /// The form height each tab was last fitted to: a form's frame also "changes" when its tab is put back in the
    /// window, at the same height, and that must not resize the window again.
    private var fittedHeights: [SettingsTab: CGFloat] = [:]
    /// `setFrame(_:display:animate:)` runs its animation before it returns; a form that changes height meanwhile is
    /// fitted once the animation is over, not in a second animation nested in the first.
    private var resizing = false
    private var refitPending = false

    private var selectedTab: SettingsTab? {
        (tabViewItems[safe: selectedTabViewItemIndex]?.identifier as? String).flatMap(SettingsTab.init(rawValue:))
    }

    func fitWindow(animated: Bool) {
        guard !resizing else {
            refitPending = true
            return
        }
        resizing = true
        defer { resizing = false }
        resize(animated: animated)
        if refitPending {
            refitPending = false
            resize(animated: animated)
        }
    }

    private func resize(animated: Bool) {
        guard let window = view.window, let item = tabViewItems[safe: selectedTabViewItemIndex], let tab = selectedTab else { return }
        window.title = item.label
        let chrome = window.frame.height - window.contentLayoutRect.height
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        let available = (visible?.height ?? 800) - chrome
        let limit = min(available, tab.maxHeight ?? .infinity)
        let measured = contentHeight(of: item, tab: tab)
        if let measured { fittedHeights[tab] = measured }
        let height = min((measured ?? SettingsTab.fallbackHeight).rounded(.up), limit.rounded(.down))
        // A tab cut short shows its scroll bar for good: an overlay scroll bar hides at rest, and a row cut at the
        // window's edge then looks like the end of the list. `.scrollIndicators(.visible)` still follows the
        // overlay style on macOS.
        if let view = item.viewController?.view, let scroll = Self.scrollView(in: view) {
            let style: NSScroller.Style = tab.maxHeight != nil ? .legacy : NSScroller.preferredScrollerStyle
            if scroll.scrollerStyle != style { scroll.scrollerStyle = style }
            scroll.autohidesScrollers = tab.maxHeight == nil
        }
        let size = CGSize(width: SettingsTab.width, height: height)
        item.viewController?.preferredContentSize = size
        let content = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard abs(content.height - window.frame.height) >= 1 || abs(content.width - window.frame.width) >= 1 else { return }
        var frame = window.frame
        frame.origin.y += frame.height - content.height
        frame.size = content.size
        // A taller tab keeps its top edge; it moves up only as far as it would leave the screen.
        if let visible, frame.minY < visible.minY { frame.origin.y = min(visible.minY, visible.maxY - frame.height) }
        window.setFrame(frame, display: true, animate: animated)
    }

    /// The height of the tab's form content: the grouped form scrolls, and its document view is as tall as its rows
    /// (shorter than the window too). Nil before the form exists.
    private func contentHeight(of item: NSTabViewItem, tab: SettingsTab) -> CGFloat? {
        guard let view = item.viewController?.view else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let document = Self.scrollView(in: view)?.documentView, document.frame.height > 0 else { return nil }
        watch(document, tab: tab)
        return document.frame.height
    }

    static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let scroll = scrollView(in: subview) { return scroll }
        }
        return nil
    }

    /// Rows that come and go (the language note, the sort fallback heading, the translucent background's sliders)
    /// change the form's height: refit then, while that tab is showing and only if its height really changed.
    private var watched: [ObjectIdentifier: NSObjectProtocol] = [:]

    private func watch(_ document: NSView, tab: SettingsTab) {
        let id = ObjectIdentifier(document)
        guard watched[id] == nil else { return }
        document.postsFrameChangedNotifications = true
        watched[id] = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: document,
                                                             queue: .main) { [weak self, weak document] _ in
            MainActor.assumeIsolated {
                guard let self, let document, !self.switching, self.selectedTab == tab,
                      abs(document.frame.height - (self.fittedHeights[tab] ?? -1)) >= 0.5 else { return }
                self.fitWindow(animated: self.view.window?.isVisible == true)
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, display, controls, formats, performance
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "settings.tab.general", defaultValue: "General")
        case .display: String(localized: "settings.tab.display", defaultValue: "Display")
        case .controls: String(localized: "settings.tab.controls", defaultValue: "Controls")
        case .formats: String(localized: "settings.tab.formats", defaultValue: "Formats")
        case .performance: String(localized: "settings.tab.performance", defaultValue: "Performance")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .display: "photo"
        case .controls: "hand.tap"
        case .formats: "doc.on.doc"
        case .performance: "speedometer"
        }
    }

    /// Every tab is as wide; each is as tall as its form (`SettingsTabController.fitWindow`), within the screen.
    static let width: CGFloat = 520
    /// Before the form has a height.
    static let fallbackHeight: CGFloat = 400

    /// The formats list is long by nature: it scrolls, with its scroll bar always shown, rather than fill the screen.
    var maxHeight: CGFloat? { self == .formats ? 560 : nil }
}

struct SettingsPane: View {
    let tab: SettingsTab
    @Bindable var settings: Settings
    let associations: FileAssociations

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralPane(settings: settings)
            case .display: DisplayPane(settings: settings)
            case .controls: ControlsPane(settings: settings)
            case .formats: FormatsPane(associations: associations)
            case .performance: PerformancePane(settings: settings)
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsTab.width)
        .frame(maxHeight: .infinity)
    }
}

private struct GeneralPane: View {
    @Bindable var settings: Settings
    @State private var language = AppLanguage.chosen ?? ""
    private let initialLanguage = AppLanguage.chosen ?? ""

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "settings.language", defaultValue: "Language"), selection: $language) {
                    Text(String(localized: "settings.language.system", defaultValue: "System default")).tag("")
                    Divider()
                    ForEach(AppLanguage.all, id: \.self) { Text(AppLanguage.nativeName($0)).tag($0) }
                }
                .onChange(of: language) { _, new in AppLanguage.chosen = new.isEmpty ? nil : new }
            } footer: {
                if language != initialLanguage {
                    Text(String(localized: "settings.language.restartNote", defaultValue: "The new language takes effect when ViVuView is reopened."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle(String(localized: "settings.sort.followFinder", defaultValue: "Sort each folder the way Finder shows it"),
                       isOn: $settings.sortFollowsFinder)
            }
            // The app's own order: the only one when the toggle is off, the fallback when it is on.
            Section {
                Picker(String(localized: "settings.sort", defaultValue: "Sort images in a folder by"), selection: $settings.sortKey) {
                    Text(String(localized: "settings.sort.name", defaultValue: "Name")).tag(Settings.SortKey.name)
                    Text(String(localized: "settings.sort.modified", defaultValue: "Date modified")).tag(Settings.SortKey.modified)
                    Text(String(localized: "settings.sort.captured", defaultValue: "Date taken")).tag(Settings.SortKey.captured)
                    Text(String(localized: "settings.sort.size", defaultValue: "File size")).tag(Settings.SortKey.size)
                }
                Toggle(String(localized: "settings.sort.ascending", defaultValue: "Ascending order"), isOn: $settings.sortAscending)
            } header: {
                if settings.sortFollowsFinder {
                    Text(String(localized: "settings.sort.fallback", defaultValue: "When Finder has no order to follow"))
                }
            } footer: {
                if settings.sortFollowsFinder {
                    Text(String(localized: "settings.sort.fallback.note",
                                defaultValue: "For example icons arranged by hand, or a folder sorted by tags or by date last opened."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Picker(String(localized: "settings.atLastImage", defaultValue: "At the last image"), selection: $settings.wrapAround) {
                    Text(String(localized: "settings.atLastImage.stop", defaultValue: "Stop")).tag(false)
                    Text(String(localized: "settings.atLastImage.wrap", defaultValue: "Wrap around to the first")).tag(true)
                }
                Toggle(String(localized: "settings.confirmTrash", defaultValue: "Ask before moving to Trash"), isOn: $settings.confirmTrash)
                Toggle(String(localized: "settings.quitOnLastWindow", defaultValue: "Quit when the window closes"), isOn: $settings.quitOnLastWindow)
            }
        }
        .toggleStyle(.switch)
    }
}

private struct DisplayPane: View {
    @Bindable var settings: Settings

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "settings.renderUnit", defaultValue: "100% size"), selection: $settings.renderUnit) {
                    Text("Point").tag(RenderUnit.point)
                    Text("Pixel").tag(RenderUnit.pixel)
                }
                .pickerStyle(.segmented)
                Picker(String(localized: "settings.openSize", defaultValue: "When opening an image"), selection: $settings.openSize) {
                    Text(String(localized: "settings.openSize.fitMax100", defaultValue: "Fit the screen, at most 100%")).tag(Settings.OpenSize.fitMax100)
                    Text(String(localized: "settings.openSize.alwaysFit", defaultValue: "Always fit the screen")).tag(Settings.OpenSize.alwaysFit)
                    Text(String(localized: "settings.openSize.always100", defaultValue: "Always 100%")).tag(Settings.OpenSize.always100)
                }
                Picker(String(localized: "settings.background", defaultValue: "Background (for transparent images)"), selection: $settings.background) {
                    Text(String(localized: "settings.background.black", defaultValue: "Black")).tag(Settings.Background.black)
                    Text(String(localized: "settings.background.darkGray", defaultValue: "Dark gray")).tag(Settings.Background.darkGray)
                    Text(String(localized: "settings.background.gray", defaultValue: "Gray")).tag(Settings.Background.gray)
                    Text(String(localized: "settings.background.lightGray", defaultValue: "Light gray")).tag(Settings.Background.lightGray)
                    Text(String(localized: "settings.background.frostedGlass", defaultValue: "Frosted glass")).tag(Settings.Background.translucent)
                    Text(String(localized: "settings.background.checkerboard", defaultValue: "Checkerboard")).tag(Settings.Background.checkerboard)
                }
                // Only for the translucent background; the window grows with the form (`SettingsTabController`).
                if settings.background == .translucent {
                    PercentSlider(title: String(localized: "settings.backdropOpacity", defaultValue: "Background opacity"), value: $settings.backdropOpacity,
                                  range: Settings.backdropRange, mark: Settings.defaultBackdropOpacity)
                    PercentSlider(title: String(localized: "settings.backdropBrightness", defaultValue: "Background brightness"), value: $settings.backdropBrightness,
                                  range: Settings.backdropRange, mark: Settings.defaultBackdropBrightness)
                }
                Picker(String(localized: "settings.titleBar", defaultValue: "Title bar"), selection: $settings.titleBar) {
                    Text(String(localized: "settings.titleBar.onHover", defaultValue: "On hover")).tag(Settings.TitleBarMode.onHover)
                    Text(String(localized: "settings.titleBar.always", defaultValue: "Always show")).tag(Settings.TitleBarMode.always)
                }
                Picker(String(localized: "settings.statusBar", defaultValue: "Status bar"), selection: $settings.statusBar) {
                    Text(String(localized: "settings.statusBar.onHover", defaultValue: "On hover")).tag(Settings.StatusBarMode.onHover)
                    Text(String(localized: "settings.statusBar.always", defaultValue: "Always show")).tag(Settings.StatusBarMode.always)
                    Text(String(localized: "settings.statusBar.never", defaultValue: "Never")).tag(Settings.StatusBarMode.never)
                }
                Toggle(String(localized: "settings.clickPinsStatusBar", defaultValue: "Click the image to pin the status bar"), isOn: $settings.clickPinsStatusBar)
                    .toggleStyle(.switch)
                    .disabled(settings.statusBar != .onHover)
            }
            Section {
                if OverlayBackground.supportsGlassStyles {
                    // Apple's two Liquid Glass variants (NSGlassEffectView.Style .regular / .clear).
                    Picker(String(localized: "settings.glass", defaultValue: "Liquid Glass"), selection: $settings.barClearGlass) {
                        Text(String(localized: "settings.glass.regular", defaultValue: "Regular")).tag(false)
                        Text(String(localized: "settings.glass.clear", defaultValue: "Clear")).tag(true)
                    }
                }
                PercentSlider(title: String(localized: "settings.barTint", defaultValue: "Darkness"), value: $settings.barTint,
                              range: Settings.barTintRange, mark: Settings.defaultBarTint)
            } header: {
                Text(String(localized: "settings.bars", defaultValue: "Title bar, status bar and other overlays"))
            }
            Section {
                Picker(String(localized: "settings.transition", defaultValue: "Image transition"), selection: $settings.transition) {
                    Text(String(localized: "settings.transition.slideFade", defaultValue: "Slide + fade")).tag(Settings.Transition.slideFade)
                    Text(String(localized: "settings.transition.fade", defaultValue: "Fade only")).tag(Settings.Transition.fade)
                    Text(String(localized: "settings.transition.none", defaultValue: "None")).tag(Settings.Transition.none)
                }
                LabeledContent(String(localized: "settings.transitionDuration", defaultValue: "Transition duration")) {
                    HStack {
                        MarkedSlider(value: $settings.transitionMilliseconds, in: Settings.transitionMillisecondsRange, mark: Settings.defaultTransitionMilliseconds)
                        Text("\(Int(settings.transitionMilliseconds)) ms").monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .frame(width: 220)
                }
            }
            Section {
                Picker(String(localized: "settings.filmstrip", defaultValue: "Filmstrip"), selection: $settings.filmstrip) {
                    Text(String(localized: "settings.filmstrip.autoHide", defaultValue: "Auto-hide")).tag(Settings.FilmstripMode.autoHide)
                    Text(String(localized: "settings.filmstrip.always", defaultValue: "Always show")).tag(Settings.FilmstripMode.always)
                }
                Picker(String(localized: "settings.filmstripThumb", defaultValue: "Filmstrip thumbnail size"), selection: $settings.filmstripThumb) {
                    Text(String(localized: "settings.thumbSize.small", defaultValue: "Small")).tag(Settings.ThumbSize.small)
                    Text(String(localized: "settings.thumbSize.medium", defaultValue: "Medium")).tag(Settings.ThumbSize.medium)
                    Text(String(localized: "settings.thumbSize.large", defaultValue: "Large")).tag(Settings.ThumbSize.large)
                }
                // A count, not a width: the columns share the window's width, so the cells grow with the window.
                LabeledContent(String(localized: "settings.galleryColumns", defaultValue: "Gallery columns")) {
                    HStack {
                        let range = Settings.galleryColumnsRange
                        Slider(value: Binding(get: { Double(settings.galleryColumns) },
                                              set: { settings.galleryColumns = Int($0.rounded()) }),
                               in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
                        Text("\(settings.galleryColumns)").monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .frame(width: 220)
                }
                Toggle(String(localized: "settings.galleryShowNames", defaultValue: "Show file names in the gallery"),
                       isOn: $settings.galleryShowNames)
            }
        }
    }
}

private struct ControlsPane: View {
    @Bindable var settings: Settings

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "settings.invertSwipe", defaultValue: "Invert swipe direction"), isOn: $settings.invertSwipe)
                Picker(String(localized: "settings.zoomStep", defaultValue: "Keyboard zoom step"), selection: $settings.zoomStep) {
                    ForEach(Settings.zoomStepChoices, id: \.self) { Text(String(format: "×%g", $0)).tag($0) }
                }
                Toggle(String(localized: "settings.keepZoom", defaultValue: "Keep zoom when changing images"), isOn: $settings.keepZoom)
            } footer: {
                HStack {
                    Spacer()
                    Button(String(localized: "settings.showShortcuts", defaultValue: "Show Shortcuts…")) { ShortcutsPanel.shared.toggle(over: nil) }
                }
            }
        }
        .toggleStyle(.switch)
    }
}

private struct PerformancePane: View {
    @Bindable var settings: Settings

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "settings.preload", defaultValue: "Images preloaded on each side"), selection: $settings.preloadEachSide) {
                    ForEach(Settings.preloadEachSideChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker(String(localized: "settings.thumbnailMemory", defaultValue: "Thumbnail memory"), selection: $settings.thumbnailMemoryMB) {
                    Text(String(localized: "settings.thumbnailMemory.auto", defaultValue: "Auto") + " (\(Settings.automaticThumbnailMemoryMB) MB)").tag(0)
                    Divider()
                    ForEach(Settings.thumbnailMemoryChoices.filter { $0 > 0 }, id: \.self) { Text("\($0) MB").tag($0) }
                }
                Picker(String(localized: "settings.tileMemory", defaultValue: "Large image memory (tiles)"), selection: $settings.tileMemoryMB) {
                    ForEach(Settings.tileMemoryChoices, id: \.self) { Text("\($0) MB").tag($0) }
                }
            } footer: {
                Text(String(localized: "settings.noDiskCache", defaultValue: "ViVuView never writes thumbnails or caches to disk."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("RAW", selection: $settings.rawMode) {
                    Text(String(localized: "settings.raw.embeddedPreview", defaultValue: "Use embedded preview")).tag(Settings.RawMode.embeddedPreview)
                    Text(String(localized: "settings.raw.full", defaultValue: "Always develop the full RAW")).tag(Settings.RawMode.fullRaw)
                }
            }
        }
    }
}

/// Formats tab (docs/UI_SPEC.md §10.1).
private struct FormatsPane: View {
    let associations: FileAssociations

    var body: some View {
        Form {
            Section {
                Text(String(localized: "formats.header", defaultValue: "Open with ViVuView when double-clicked in Finder:"))
                if !associations.canAssociate {
                    Label(String(localized: "formats.moveToApplications", defaultValue: "Move ViVuView to the Applications folder before associating formats."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if !associations.message.isEmpty {
                    Label(associations.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            ForEach(ImageFormat.Group.allCases, id: \.self) { group in
                Section {
                    // The rows and buttons are off while associating is not possible, never the form: a disabled
                    // form does not scroll either.
                    ForEach(associations.rows.filter { $0.format.group == group }) { row in
                        Toggle(isOn: Binding(get: { row.ours }, set: { on in
                            Task { await associations.set([row.format], on: on) }
                        })) {
                            // One line per format so a whole group fits without scrolling.
                            HStack(spacing: 8) {
                                Text(row.format.name)
                                Text(detail(row)).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .disabled(locked)
                    }
                } header: {
                    HStack {
                        Text(title(group))
                        Spacer()
                        Button(String(localized: "formats.selectGroup", defaultValue: "Select group")) {
                            Task { await associations.set(FormatCatalog.all.filter { $0.group == group }, on: true) }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(locked)
                    }
                }
            }
            Section {
                HStack {
                    Button(String(localized: "formats.selectAll", defaultValue: "Select All")) { Task { await associations.set(FormatCatalog.all, on: true) } }
                    Button(String(localized: "formats.deselectAll", defaultValue: "Deselect All")) { Task { await associations.set(FormatCatalog.all, on: false) } }
                }
                .disabled(locked)
            } footer: {
                Text(String(localized: "formats.finderHint", defaultValue: "You can also change this in Finder: select a file → Get Info → Open with → Change All."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var locked: Bool { !associations.canAssociate || associations.busy }

    private func detail(_ row: FileAssociations.Row) -> String {
        let extensions = row.format.extensions.map { "." + $0 }.joined(separator: " ")
        let handler = row.ours ? "ViVuView" : row.handlerName
        return "\(extensions) · \(handler)"
    }

    private func title(_ group: ImageFormat.Group) -> String {
        switch group {
        case .common: String(localized: "formats.group.common", defaultValue: "Common images")
        case .raw: String(localized: "formats.group.cameraRAW", defaultValue: "Camera RAW")
        case .special: String(localized: "formats.group.specialized", defaultValue: "Specialized")
        }
    }
}

/// A labeled `MarkedSlider` of a 0…1 value shown as a percentage.
struct PercentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let mark: Double

    var body: some View {
        LabeledContent(title) {
            HStack {
                MarkedSlider(value: $value, in: range, mark: mark)
                Text(verbatim: "\(Int((value * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }
            .frame(width: 220)
        }
    }
}

/// A slider with a small tick under the track at the default value; the knob snaps to it when dragged close.
struct MarkedSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let mark: Double

    /// Distance from the track ends to where the knob's center stops (half the knob's width).
    private static let knobInset: CGFloat = 10
    private static let snapFraction = 0.02

    init(value: Binding<Double>, in range: ClosedRange<Double>, mark: Double) {
        _value = value
        self.range = range
        self.mark = mark
    }

    var body: some View {
        let span = range.upperBound - range.lowerBound
        let snapping = Binding<Double>(
            get: { value },
            set: { value = abs($0 - mark) < span * Self.snapFraction ? mark : $0 })
        Slider(value: snapping, in: range)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { proxy in
                    let travel = proxy.size.width - 2 * Self.knobInset
                    Capsule()
                        .fill(.tertiary)
                        .frame(width: 2, height: 5)
                        .position(x: Self.knobInset + travel * (mark - range.lowerBound) / span, y: proxy.size.height + 6)
                }
                .allowsHitTesting(false)
            }
    }
}
