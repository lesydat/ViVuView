import AppKit

/// The filter field over the gallery grid (docs/UI_SPEC.md §8), Spotlight style: a glass capsule under the bar
/// with a magnifier, the text, the match count and a clear button. A real text field, so input methods (Vietnamese
/// Telex, Japanese…) work; the arrows, Enter, Page keys and Esc are handed to the gallery.
@MainActor
final class GalleryFilterField: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 32
    /// Room kept for the field between the bar and the grid, points.
    static let rowHeight: Double = 48
    static let maxWidth: CGFloat = 520

    private let field = FilterTextField()
    private let countLabel = NSTextField(labelWithString: "")
    private let clearButton: NSButton
    var onChange: ((String) -> Void)?
    var onKey: ((KeyBindings.Key) -> Void)?

    override init(frame frameRect: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let clearImage = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config)
        clearButton = NSButton(image: clearImage ?? NSImage(), target: nil, action: nil)
        super.init(frame: frameRect)
        appearance = NSAppearance(named: .darkAqua)
        let magnifier = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)) ?? NSImage())
        magnifier.contentTintColor = NSColor(white: 1, alpha: 0.7)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.textColor = .white
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(
            string: String(localized: "gallery.filter.placeholder", defaultValue: "Filter by name"),
            attributes: [.foregroundColor: NSColor(white: 1, alpha: 0.45), .font: NSFont.systemFont(ofSize: 15)])
        field.delegate = self
        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countLabel.textColor = NSColor(white: 1, alpha: 0.55)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        clearButton.isBordered = false
        clearButton.contentTintColor = NSColor(white: 1, alpha: 0.55)
        clearButton.target = self
        clearButton.action = #selector(clearPressed)
        clearButton.toolTip = String(localized: "gallery.filter.clearHelp", defaultValue: "Clear the filter (Esc)")
        clearButton.isHidden = true
        // The text takes the room the magnifier, the count and the clear button leave.
        let row = NSView()
        for view in [magnifier, field, countLabel, clearButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        field.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        field.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        NSLayoutConstraint.activate([
            magnifier.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
            magnifier.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: magnifier.trailingAnchor, constant: 8),
            field.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 8),
            countLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            clearButton.leadingAnchor.constraint(equalTo: countLabel.trailingAnchor, constant: 8),
            clearButton.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
            clearButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        let background = OverlayBackground.make(content: row, cornerRadius: Self.height / 2)
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var text: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            clearButton.isHidden = newValue.isEmpty
            // Setting the text while editing selects all of it: keep the caret at the end instead.
            field.currentEditor()?.selectedRange = NSRange(location: (newValue as NSString).length, length: 0)
        }
    }

    /// "12/384" while filtering, empty otherwise.
    var count: String {
        get { countLabel.stringValue }
        set { countLabel.stringValue = newValue }
    }

    func focus() {
        guard let window, field.currentEditor() == nil else { return }
        window.makeFirstResponder(field)
        // Caret at the end, not the whole text selected.
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    /// Typing that reached the gallery instead of the field (the grid had the focus, or a script).
    func append(_ characters: String) { setText(text + characters) }

    func deleteBackward() {
        guard !text.isEmpty else { return }
        setText(String(text.dropLast()))
    }

    private func setText(_ value: String) {
        text = value
        onChange?(value)
    }

    @objc private func clearPressed() { setText("") }

    func controlTextDidChange(_ obj: Notification) {
        clearButton.isHidden = field.stringValue.isEmpty
        onChange?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let key: KeyBindings.Key
        switch selector {
        case #selector(NSResponder.moveUp(_:)): key = .up
        case #selector(NSResponder.moveDown(_:)): key = .down
        case #selector(NSResponder.moveLeft(_:)): key = .left
        case #selector(NSResponder.moveRight(_:)): key = .right
        case #selector(NSResponder.insertNewline(_:)): key = .enter
        case #selector(NSResponder.cancelOperation(_:)): key = .escape
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): key = .pageUp
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): key = .pageDown
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)), #selector(NSResponder.moveToBeginningOfDocument(_:)): key = .home
        case #selector(NSResponder.scrollToEndOfDocument(_:)), #selector(NSResponder.moveToEndOfDocument(_:)): key = .end
        default: return false
        }
        onKey?(key)
        return true
    }
}

/// The app has no Edit menu (nothing else edits text), so the text keys a menu would give are handled here:
/// select all, copy, cut, paste.
final class FilterTextField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let editor = currentEditor(), event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "a": editor.selectAll(nil)
        case "c": editor.copy(nil)
        case "x": editor.cut(nil)
        case "v": editor.paste(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
