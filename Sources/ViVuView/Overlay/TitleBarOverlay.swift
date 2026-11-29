import AppKit

/// Hover title bar (docs/UI_SPEC.md §2.2): file name in the middle, info / gallery / filmstrip
/// buttons on the right. The standard traffic lights sit on top of it on the left.
@MainActor
final class TitleBarOverlay: NSView {
    /// Actual height follows the system title bar (`ViewerWindow.titleBarHeight`), so the traffic lights sit centered in it.
    static let minimumHeight: CGFloat = 28
    private let titleLabel = NSTextField(labelWithString: "")
    private let chip = FilterChip()
    var onCommand: ((Command) -> Void)? {
        didSet { chip.onCommand = onCommand }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = NSColor(white: 1, alpha: 0.92)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        let holder = TextShadowHolder()
        // The name and, while the viewer is filtered, the filter chip next to it (docs/UI_SPEC.md §2.2).
        let center = NSStackView(views: [titleLabel, chip])
        center.spacing = 8
        center.alignment = .centerY
        center.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chip.isHidden = true
        holder.addSubview(center)
        let buttons = NSStackView(views: [
            button("info.circle", String(localized: "titleBar.info", defaultValue: "Info (I)"), .toggleInfo),
            button("square.grid.2x2", String(localized: "titleBar.gallery", defaultValue: "Gallery (G)"), .toggleGallery),
            button("film", String(localized: "titleBar.filmstrip", defaultValue: "Filmstrip (T)"), .toggleFilmstrip),
        ])
        buttons.spacing = 4
        buttons.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(buttons)
        NSLayoutConstraint.activate([
            center.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            center.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            center.leadingAnchor.constraint(greaterThanOrEqualTo: holder.leadingAnchor, constant: 96),
            center.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8),
            buttons.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -8),
            buttons.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])
        let background = OverlayBackground.make(content: holder)
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var title: String {
        get { titleLabel.stringValue }
        set { titleLabel.stringValue = newValue }
    }

    /// The filter the viewer browses with, shown as a chip after the name; nil hides it.
    var filter: String? {
        get { chip.isHidden ? nil : chip.text }
        set {
            chip.text = newValue ?? ""
            chip.isHidden = newValue == nil
        }
    }

    private func button(_ symbol: String, _ tip: String, _ command: Command) -> NSButton {
        // Same symbol size as the gallery bar's buttons (15pt).
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(pressed(_:)))
        button.isBordered = false
        button.contentTintColor = NSColor(white: 1, alpha: 0.85)
        button.toolTip = tip
        button.identifier = NSUserInterfaceItemIdentifier(command.rawValue)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    @objc private func pressed(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let command = Command(rawValue: raw) else { return }
        onCommand?(command)
    }

    /// Dragging the bar moves the window, like a real title bar.
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}

/// "🔍 đà lạt ✕" after the file name while the viewer is filtered: the text edits the filter (opens the gallery
/// with it), the cross clears it.
@MainActor
final class FilterChip: NSView {
    private let edit: NSButton
    private let clear: NSButton
    var onCommand: ((Command) -> Void)?

    init() {
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        edit = NSButton(title: "", image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage(), target: nil, action: nil)
        clear = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage(), target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.16).cgColor
        for button in [edit, clear] {
            button.isBordered = false
            button.contentTintColor = NSColor(white: 1, alpha: 0.9)
            button.target = self
            button.font = .systemFont(ofSize: 12, weight: .medium)
        }
        edit.imagePosition = .imageLeading
        edit.lineBreakMode = .byTruncatingTail
        edit.action = #selector(editPressed)
        edit.toolTip = String(localized: "titleBar.filterEdit", defaultValue: "Change the filter (/)")
        clear.action = #selector(clearPressed)
        clear.toolTip = String(localized: "titleBar.filterClear", defaultValue: "Show the whole folder (⇧⌘F)")
        let row = NSStackView(views: [edit, clear])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 2, left: 8, bottom: 2, right: 7)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 20),
            edit.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var text: String {
        get { edit.title }
        set { edit.title = newValue }
    }

    @objc private func editPressed() { onCommand?(.filter) }
    @objc private func clearPressed() { onCommand?(.clearFilter) }
}
