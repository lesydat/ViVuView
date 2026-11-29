import Foundation
import Testing
@testable import ViVuCore

@Suite struct NameFilterTests {
    @Test func matchesWordsIgnoringCaseAndDiacritics() {
        #expect(NameFilter("da lat").matches("Đà Lạt 2026.jpg"))
        #expect(NameFilter("ĐÀ").matches("da-nang.png"))
        #expect(NameFilter("lat da").matches("Đà Lạt.jpg"))           // words in any order
        #expect(!NameFilter("da hue").matches("Đà Lạt.jpg"))          // every word must match
        #expect(NameFilter(".PNG").matches("pattern.png"))
        #expect(!NameFilter(".png").matches("orientation-1.jpg"))
        #expect(NameFilter("ｐａｔ").matches("pattern.png"))             // full-width letters
    }

    @Test func emptyOrBlankFilterKeepsEverything() {
        let entries = ["a.jpg", "b.png"].map { FolderEntry(url: URL(fileURLWithPath: "/x/\($0)"), fileSize: 0, modified: .distantPast, created: .distantPast) }
        #expect(!NameFilter("").isActive)
        #expect(!NameFilter("   ").isActive)
        #expect(NameFilter("  ").apply(entries) == entries)
        #expect(NameFilter("png").apply(entries).map(\.name) == ["b.png"])
        #expect(NameFilter.none == NameFilter(""))
    }
}
