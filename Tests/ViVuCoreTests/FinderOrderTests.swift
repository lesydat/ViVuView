import Foundation
import Testing
@testable import ViVuCore

/// Writes `.DS_Store` files the way Finder lays them out (header, allocator block, DSDB header, B-tree nodes), so the
/// reader is tested on trees of one leaf and of several.
enum DSStoreWriter {
    typealias Entry = (name: String, code: String, value: DSStore.Value)

    static func make(_ entries: [Entry], perLeaf: Int = 1000) -> Data {
        let blockSize = 4096
        // Leaves of `perLeaf` records, each followed by one separator record that goes up into the root node.
        var leaves: [[Entry]] = []
        var separators: [Entry] = []
        var rest = entries[...]
        while !rest.isEmpty {
            leaves.append(Array(rest.prefix(perLeaf)))
            rest = rest.dropFirst(perLeaf)
            if let next = rest.first {
                separators.append(next)
                rest = rest.dropFirst()
                if rest.isEmpty { leaves.append([]) }
            }
        }
        if leaves.isEmpty { leaves = [[]] }
        // Blocks: 0 the DSDB header, 1… the leaves, then the root node when there are several leaves.
        var nodes: [Data] = leaves.map { node(rightmost: 0, items: $0.map { (nil, $0) }) }
        let rootID: Int
        if leaves.count > 1 {
            let items = separators.enumerated().map { (UInt32($0.offset + 1), $0.element) }
            nodes.append(node(rightmost: UInt32(leaves.count), items: items))
            rootID = nodes.count
        } else {
            rootID = 1
        }
        var header = Data()
        for word in [rootID, leaves.count > 1 ? 1 : 0, entries.count, nodes.count, 0x1000] { header.u32(word) }
        let blocks = [header] + nodes
        // Block i lives at (i + 1) × 4096; the allocator's own block after them.
        var allocator = Data()
        allocator.u32(blocks.count)
        allocator.u32(0)
        for i in 0..<256 { allocator.u32(i < blocks.count ? (i + 1) * blockSize | 12 : 0) }
        allocator.u32(1)
        allocator.append(4)
        allocator.append(contentsOf: Array("DSDB".utf8))
        allocator.u32(0)
        for _ in 0..<32 { allocator.u32(0) }
        let allocatorOffset = (blocks.count + 1) * blockSize
        var file = Data()
        file.u32(1)
        file.append(contentsOf: Array("Bud1".utf8))
        file.u32(allocatorOffset)
        file.u32(allocator.count)
        file.u32(allocatorOffset)
        file.append(Data(count: 16))
        for (i, block) in blocks.enumerated() {
            file.append(Data(count: 4 + (i + 1) * blockSize - file.count))
            file.append(block)
        }
        file.append(Data(count: 4 + allocatorOffset - file.count))
        file.append(allocator)
        return file
    }

    static func node(rightmost: UInt32, items: [(UInt32?, Entry)]) -> Data {
        var data = Data()
        data.u32(Int(rightmost))
        data.u32(items.count)
        for (child, entry) in items {
            if let child { data.u32(Int(child)) }
            data.append(record(entry))
        }
        return data
    }

    static func record(_ entry: Entry) -> Data {
        var data = Data()
        let name = Array(entry.name.utf16)
        data.u32(name.count)
        for unit in name { data.append(UInt8(unit >> 8)); data.append(UInt8(unit & 0xFF)) }
        data.append(contentsOf: Array(entry.code.utf8))
        switch entry.value {
        case .long(let v): data.append(contentsOf: Array("long".utf8)); data.u32(Int(v))
        case .bool(let v): data.append(contentsOf: Array("bool".utf8)); data.append(v ? 1 : 0)
        case .blob(let v): data.append(contentsOf: Array("blob".utf8)); data.u32(v.count); data.append(v)
        case .type(let v): data.append(contentsOf: Array("type".utf8)); data.append(contentsOf: Array(v.utf8))
        case .ustr(let v):
            data.append(contentsOf: Array("ustr".utf8))
            let units = Array(v.utf16)
            data.u32(units.count)
            for unit in units { data.append(UInt8(unit >> 8)); data.append(UInt8(unit & 0xFF)) }
        case .wide(let v): data.append(contentsOf: Array("comp".utf8)); data.u32(Int(v >> 32)); data.u32(Int(v & 0xFFFF_FFFF))
        }
        return data
    }

    static func plist(_ object: [String: Any]) -> DSStore.Value {
        .blob(try! PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0))
    }
}

private extension Data {
    mutating func u32(_ value: Int) {
        let v = UInt32(truncatingIfNeeded: value)
        append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
    }
}

@Suite struct DSStoreTests {
    @Test func readsEveryValueType() throws {
        let entries: [DSStoreWriter.Entry] = [
            (".", "vstl", .type("Nlsv")),
            ("a", "dscl", .bool(true)),
            ("a", "GRP0", .ustr("Date Added")),
            ("b", "vSrn", .long(1)),
            ("b", "lg1S", .wide(0x1_0000_0002)),
            ("c", "lsvC", DSStoreWriter.plist(["sortColumn": "size"])),
        ]
        let store = try DSStore(data: DSStoreWriter.make(entries))
        #expect(store.records.map(\.code) == entries.map(\.code))
        #expect(store.records.map(\.value) == entries.map(\.value))
        #expect(store.values(for: "a")["GRP0"]?.string == "Date Added")
        #expect(store.values(for: "c")["lsvC"]?.propertyList?["sortColumn"] as? String == "size")
    }

    @Test func readsTreesOfSeveralNodes() throws {
        let entries: [DSStoreWriter.Entry] = (0..<11).map { (String(format: "file%02d", $0), "vSrn", .long(UInt32($0))) }
        let store = try DSStore(data: DSStoreWriter.make(entries, perLeaf: 3))
        #expect(store.records.map(\.name) == entries.map(\.name))
    }

    @Test func namesMatchComposedOrNot() throws {
        let store = try DSStore(data: DSStoreWriter.make([("Ảnh", "vstl", .type("icnv"))]))
        #expect(store.values(for: "A\u{0309}nh".decomposedStringWithCanonicalMapping)["vstl"]?.string == "icnv")
    }

    @Test func damagedFilesThrow() throws {
        let good = DSStoreWriter.make([("a", "vstl", .type("Nlsv"))])
        #expect(throws: DSStore.ReadError.self) { try DSStore(data: good.prefix(100)) }
        var badMagic = good
        badMagic[5] = 0
        #expect(throws: DSStore.ReadError.self) { try DSStore(data: badMagic) }
        // A node whose child is itself.
        var loop = good
        let node = 4 + 2 * 4096
        loop.replaceSubrange(node..<node + 4, with: [0, 0, 0, 1])
        #expect(throws: DSStore.ReadError.self) { try DSStore(data: loop) }
        #expect(throws: DSStore.ReadError.self) { try DSStore(data: Data()) }
    }
}

@Suite struct FinderOrderTests {
    typealias Defaults = FinderOrder.Defaults
    let none = Defaults()

    func list(_ column: String, ascending: Bool?, legacy: Bool = false) -> DSStore.Value {
        let entry: [String: Any] = ascending.map { ["ascending": $0, "width": 100] } ?? ["width": 100]
        let columns: Any = legacy ? [column: entry] as [String: Any]
            : [["identifier": "name", "ascending": true], entry.merging(["identifier": column]) { a, _ in a }]
        return DSStoreWriter.plist(["sortColumn": column, "columns": columns])
    }

    @Test func listViewFollowsTheSortColumnAndItsDirection() {
        let order = FinderOrder.order(records: ["vstl": .type("Nlsv"), "lsvC": list("dateAdded", ascending: false)], defaults: none)
        #expect(order == FolderOrder(key: .added, ascending: false))
        let legacy = FinderOrder.order(records: ["vstl": .type("Nlsv"), "lsvp": list("size", ascending: true, legacy: true)], defaults: none)
        #expect(legacy == FolderOrder(key: .size, ascending: true))
        // No direction stored: the column's first-click direction.
        let bare = FinderOrder.order(records: ["vstl": .type("Nlsv"), "lsvC": list("dateModified", ascending: nil)], defaults: none)
        #expect(bare == FolderOrder(key: .modified, ascending: false))
    }

    @Test func currentListOptionsWinOverStaleOnes() {
        let records: [String: DSStore.Value] = ["vstl": .type("Nlsv"), "lsvC": list("kind", ascending: true),
                                                "lsvp": list("name", ascending: true, legacy: true)]
        #expect(FinderOrder.order(records: records, defaults: none) == FolderOrder(key: .kind, ascending: true))
    }

    @Test func iconsAndGalleryUseSortByInItsNaturalDirection() {
        let icons = FinderOrder.order(records: ["vstl": .type("icnv"), "icvp": DSStoreWriter.plist(["arrangeBy": "dateModified"])],
                                      defaults: none)
        #expect(icons == FolderOrder(key: .modified, ascending: false))
        let gallery = Defaults(viewStyle: "glyv", galleryArrange: "name")
        #expect(FinderOrder.order(records: [:], defaults: gallery) == FolderOrder(key: .name, ascending: true))
    }

    @Test func iconsPlacedByHandHaveNoOrder() {
        for arrange in ["none", "grid"] {
            let records: [String: DSStore.Value] = ["vstl": .type("icnv"), "icvp": DSStoreWriter.plist(["arrangeBy": arrange])]
            #expect(FinderOrder.order(records: records, defaults: none) == nil)
        }
        // Out of the box Finder shows icons; without a Sort By they are placed by hand.
        #expect(FinderOrder.order(records: [:], defaults: none) == nil)
    }

    @Test func keysViVuViewCannotReadHaveNoOrder() {
        #expect(FinderOrder.order(records: ["vstl": .type("Nlsv"), "lsvC": list("dateLastOpened", ascending: false)], defaults: none) == nil)
        #expect(FinderOrder.order(records: ["vstl": .type("Nlsv"), "lsvC": list("label", ascending: true)], defaults: none) == nil)
    }

    @Test func foldersWithoutOptionsUseFindersDefaults() {
        let defaults = Defaults(viewStyle: "Nlsv", list: ["sortColumn": "size", "columns": [["identifier": "size", "ascending": false]]],
                                groupBy: "Kind")
        #expect(FinderOrder.order(records: [:], defaults: defaults) == FolderOrder(key: .size, ascending: false, group: .kind))
        // The folder's own group wins.
        #expect(FinderOrder.order(records: ["GRP0": .ustr("None")], defaults: defaults)?.group == FolderGroup.none)
        let columns = Defaults(viewStyle: "clmv", columnArrange: "modd")
        #expect(FinderOrder.order(records: [:], defaults: columns) == FolderOrder(key: .modified, ascending: false))
    }

    @Test func groupsByKindAndDate() {
        let records: [String: DSStore.Value] = ["vstl": .type("Nlsv"), "lsvC": list("name", ascending: true)]
        for (name, group) in [("Kind", FolderGroup.kind), ("Date Added", .added), ("Date Modified", .modified),
                              ("Date Created", .captured), ("Size", .none), ("Tags", .none)] {
            var withGroup = records
            withGroup["GRP0"] = .ustr(name)
            #expect(FinderOrder.order(records: withGroup, defaults: none)?.group == group)
        }
    }

    @Test func readsTheParentsRecordForTheFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vivu-finder-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("Ảnh")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Older Finders: the folder's own file, under "."; current ones: the parent's, under the folder's name.
        try DSStoreWriter.make([(".", "vstl", .type("icnv")), (".", "icvp", DSStoreWriter.plist(["arrangeBy": "size"]))])
            .write(to: folder.appendingPathComponent(".DS_Store"))
        #expect(FinderOrder.records(for: folder)["vstl"]?.string == "icnv")
        try DSStoreWriter.make([("Ảnh".decomposedStringWithCanonicalMapping, "vstl", .type("Nlsv")),
                                ("other", "vstl", .type("glyv"))])
            .write(to: root.appendingPathComponent(".DS_Store"))
        let records = FinderOrder.records(for: folder)
        #expect(records["vstl"]?.string == "Nlsv")
        #expect(records["icvp"] != nil)
    }
}

@Suite struct FinderSortingTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    let now = Date(timeIntervalSince1970: 1_795_000_000) // 2026-11-18, UTC

    func entry(_ name: String, daysAgo: Double? = nil, kind: String? = nil, size: Int64 = 0) -> FolderEntry {
        FolderEntry(url: URL(fileURLWithPath: "/tmp/\(name)"), fileSize: size, modified: .distantPast, created: .distantPast,
                    added: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }, kind: kind)
    }

    @Test func dateGroupsComeNewestFirstWithTheSortInside() {
        let entries = [entry("z-today", daysAgo: 0.1), entry("a-today", daysAgo: 0.2), entry("b-week", daysAgo: 3),
                       entry("a-week", daysAgo: 6), entry("old", daysAgo: 400), entry("month", daysAgo: 20), entry("never")]
        let order = FolderOrder(key: .name, ascending: true, group: .added)
        let names = FolderIndex.sorted(entries, by: order, now: now, calendar: calendar).map(\.name)
        #expect(names == ["a-today", "z-today", "a-week", "b-week", "month", "old", "never"])
    }

    @Test func dateGroupsOfThisYearByMonthThenYears() {
        let day = 86_400.0
        let base = now.timeIntervalSince1970
        let date: (Double) -> Date? = { Date(timeIntervalSince1970: base - $0 * day) }
        let groups = [45.0, 80, 400, 800].map { FolderIndex.dateGroup(date($0), now: now, calendar: calendar) }
        #expect(groups == groups.sorted())
        #expect(Set(groups).count == 4)
        #expect(FolderIndex.dateGroup(nil, now: now, calendar: calendar) == Int.max)
    }

    @Test func sortsByDateAddedAndKind() {
        let entries = [entry("b.png", daysAgo: 2, kind: "PNG image"), entry("a.jpg", daysAgo: 1, kind: "JPEG image"),
                       entry("c.jpg", daysAgo: 3, kind: "JPEG image")]
        #expect(FolderIndex.sorted(entries, by: FolderOrder(key: .added, ascending: false)).map(\.name) == ["a.jpg", "b.png", "c.jpg"])
        #expect(FolderIndex.sorted(entries, by: FolderOrder(key: .kind, ascending: true)).map(\.name) == ["a.jpg", "c.jpg", "b.png"])
        let kindGroups = FolderOrder(key: .name, ascending: false, group: .kind)
        #expect(FolderIndex.sorted(entries, by: kindGroups).map(\.name) == ["c.jpg", "a.jpg", "b.png"])
    }

    @Test func scanReadsKindAndDateAddedOnlyWhenNeeded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vivu-kind-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["a.png", "b.jpg"] { try Data([1]).write(to: dir.appendingPathComponent(name)) }
        let plain = try FolderIndex.scan(dir, order: FolderOrder(key: .name, ascending: true))
        #expect(plain.allSatisfy { $0.kind == nil && $0.added == nil })
        let byKind = try FolderIndex.scan(dir, order: FolderOrder(key: .kind, ascending: true, group: .added))
        #expect(byKind.allSatisfy { $0.kind != nil && $0.added != nil })
    }
}
