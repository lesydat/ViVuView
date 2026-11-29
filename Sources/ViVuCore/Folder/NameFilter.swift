import Foundation

/// Filter by file name (docs/UI_SPEC.md §8): every word typed must appear in the name, ignoring case and
/// diacritics, so "da lat" finds "Đà Lạt.jpg" and ".png" finds the PNG files.
public struct NameFilter: Sendable, Equatable {
    /// What was typed, as typed.
    public let text: String
    private let words: [String]

    public static let none = NameFilter("")

    public init(_ text: String) {
        self.text = text
        words = Self.fold(text).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Nothing to filter by (empty or only spaces).
    public var isActive: Bool { !words.isEmpty }

    public func matches(_ name: String) -> Bool {
        guard isActive else { return true }
        let folded = Self.fold(name)
        return words.allSatisfy { folded.contains($0) }
    }

    public func apply(_ entries: [FolderEntry]) -> [FolderEntry] {
        isActive ? entries.filter { matches($0.name) } : entries
    }

    /// Lowercase, without diacritics. Đ/đ is a letter of its own, not a D with a mark, so folding leaves it: it is
    /// mapped to d by hand.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "d")
    }
}
