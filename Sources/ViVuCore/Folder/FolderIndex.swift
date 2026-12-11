import Foundation
import os

/// One image file in a folder, with what sorting needs. Never reads file contents (docs/TECH_SPEC.md §5.1).
public struct FolderEntry: Hashable, Sendable {
    public let url: URL
    public let name: String
    public let fileSize: Int64
    public let modified: Date
    public let created: Date
    /// When the file came into the folder; only read when Finder's order needs it.
    public let added: Date?
    /// Finder's "Kind" ("JPEG image"); only read when Finder's order needs it.
    public let kind: String?

    public init(url: URL, fileSize: Int64, modified: Date, created: Date, added: Date? = nil, kind: String? = nil) {
        self.url = url
        self.name = url.lastPathComponent
        self.fileSize = fileSize
        self.modified = modified
        self.created = created
        self.added = added
        self.kind = kind
    }

    /// The same file under another spelling of its URL (`FolderIndex.keepingURLs`).
    public func with(url: URL) -> FolderEntry {
        FolderEntry(url: url, fileSize: fileSize, modified: modified, created: created, added: added, kind: kind)
    }
}

public enum FolderSort: String, Sendable, CaseIterable {
    /// File name like Finder (numbers compared as numbers).
    case name
    case modified
    /// Capture date; uses the file creation date, which cameras and phones set to the capture time.
    case captured
    case size
    /// Date added to the folder (Finder only).
    case added
    /// Finder's "Kind" (Finder only).
    case kind
}

/// Finder's "Group By", as far as ViVuView follows it: groups by kind and by date. Groups come before the sort
/// order; inside a group the sort order applies.
public enum FolderGroup: String, Sendable {
    case none
    case kind
    case added
    case modified
    case captured
}

/// How a folder's images are ordered: the app's sort setting, or what Finder shows for that folder.
public struct FolderOrder: Sendable, Equatable, CustomStringConvertible {
    public var key: FolderSort
    public var ascending: Bool
    public var group: FolderGroup

    public init(key: FolderSort, ascending: Bool, group: FolderGroup = .none) {
        self.key = key
        self.ascending = ascending
        self.group = group
    }

    /// For scripts: "added/desc", "name/asc/group:kind".
    public var description: String {
        "\(key.rawValue)/\(ascending ? "asc" : "desc")" + (group == .none ? "" : "/group:\(group.rawValue)")
    }

    var needsAdded: Bool { key == .added || group == .added }
    var needsKind: Bool { key == .kind || group == .kind }
}

/// The image files of one folder, sorted; scanned off the main thread.
public enum FolderIndex {
    static let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .creationDateKey,
                                         .isRegularFileKey, .isHiddenKey]

    /// Lists and sorts the image files in `folder`. Blocking: call from a background queue.
    public static func scan(_ folder: URL, sort: FolderSort, ascending: Bool) throws -> [FolderEntry] {
        try scan(folder, order: FolderOrder(key: sort, ascending: ascending))
    }

    /// Lists and sorts the image files in `folder`. Blocking: call from a background queue.
    public static func scan(_ folder: URL, order: FolderOrder) throws -> [FolderEntry] {
        var keys = keys
        if order.needsAdded { keys.append(.addedToDirectoryDateKey) }
        if order.needsKind { keys.append(.localizedTypeDescriptionKey) }
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        var entries: [FolderEntry] = []
        entries.reserveCapacity(urls.count)
        for url in urls where FormatCatalog.isImage(url) {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile ?? true else { continue }
            entries.append(FolderEntry(url: url, fileSize: Int64(values?.fileSize ?? 0),
                                       modified: values?.contentModificationDate ?? .distantPast,
                                       created: values?.creationDate ?? values?.contentModificationDate ?? .distantPast,
                                       added: values?.addedToDirectoryDate, kind: values?.localizedTypeDescription))
        }
        return sorted(entries, by: order)
    }

    /// A scan spells each name the way the disk stores it, while a URL made from a path (`URL(fileURLWithPath:)`:
    /// what Finder, `open` and the command line hand over) spells it decomposed (NFD). A name stored precomposed
    /// (NFC, as browsers save "Bảng.png") then has two URLs that are not `==` although their paths are, and whatever
    /// the app keys by URL (decodes, thumbnails) loses the file. Files in `known`, URLs of files in the scanned folder,
    /// keep the URL the app already uses. Matched by name (String equality follows canonical equivalence, so a
    /// precomposed name meets its decomposed spelling): ~2 ms per known URL in a folder of 100 000 files.
    public static func keepingURLs(_ known: [URL], in entries: [FolderEntry]) -> [FolderEntry] {
        var entries = entries
        for url in known {
            let name = url.lastPathComponent
            guard let i = entries.firstIndex(where: { $0.name == name }), entries[i].url != url else { continue }
            entries[i] = entries[i].with(url: url)
        }
        return entries
    }

    public static func sorted(_ entries: [FolderEntry], by sort: FolderSort, ascending: Bool) -> [FolderEntry] {
        sorted(entries, by: FolderOrder(key: sort, ascending: ascending))
    }

    /// `now` and `calendar` place the date groups (Today, Yesterday, …).
    public static func sorted(_ entries: [FolderEntry], by order: FolderOrder, now: Date = Date(),
                              calendar: Calendar = .current) -> [FolderEntry] {
        let byName: (FolderEntry, FolderEntry) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        func by<T: Comparable>(_ value: @escaping (FolderEntry) -> T) -> (FolderEntry, FolderEntry) -> Bool {
            { a, b in
                let x = value(a), y = value(b)
                return x == y ? byName(a, b) : x < y
            }
        }
        var result: [FolderEntry]
        switch order.key {
        case .name: result = entries.sorted(by: byName)
        case .modified: result = entries.sorted(by: by(\.modified))
        case .captured: result = entries.sorted(by: by(\.created))
        case .size: result = entries.sorted(by: by(\.fileSize))
        case .added: result = entries.sorted(by: by { $0.added ?? .distantPast })
        case .kind:
            result = entries.sorted { a, b in
                switch (a.kind ?? "").localizedStandardCompare(b.kind ?? "") {
                case .orderedSame: byName(a, b)
                case let side: side == .orderedAscending
                }
            }
        }
        if !order.ascending { result.reverse() }
        guard order.group != .none else { return result }
        // Groups in Finder's order (kinds A–Z, dates newest first); the sorted order inside each.
        let ranked = result.enumerated().map { (index: $0.offset, entry: $0.element) }
        switch order.group {
        case .none:
            return result
        case .kind:
            return ranked.sorted { a, b in
                switch (a.entry.kind ?? "").localizedStandardCompare(b.entry.kind ?? "") {
                case .orderedSame: a.index < b.index
                case let side: side == .orderedAscending
                }
            }.map(\.entry)
        case .added, .modified, .captured:
            let group = order.group
            func date(_ entry: FolderEntry) -> Date? {
                switch group {
                case .added: entry.added
                case .modified: entry.modified
                default: entry.created
                }
            }
            let buckets = ranked.map { dateGroup(date($0.entry), now: now, calendar: calendar) }
            return ranked.sorted { a, b in
                let x = buckets[a.index], y = buckets[b.index]
                return x == y ? a.index < b.index : x < y
            }.map(\.entry)
        }
    }

    /// Finder's date groups, newest first: Today, Yesterday, Previous 7 Days, Previous 30 Days, then each earlier
    /// month of this year, then each earlier year; no date last.
    static func dateGroup(_ date: Date?, now: Date, calendar: Calendar) -> Int {
        guard let date, date > .distantPast else { return Int.max }
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
        if days <= 0 { return 0 }
        if days == 1 { return 1 }
        if days <= 7 { return 2 }
        if days <= 30 { return 3 }
        let year = calendar.component(.year, from: date), thisYear = calendar.component(.year, from: now)
        if year == thisYear { return 100 + (12 - calendar.component(.month, from: date)) }
        return 1000 + max(0, thisYear - year)
    }
}

/// Watches a folder for added, removed or renamed files; calls back (debounced) on the main actor.
public final class FolderWatcher: @unchecked Sendable {
    // Sendable: `source` is created once and only cancelled from deinit.
    private let source: DispatchSourceFileSystemObject

    public init?(folder: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                           queue: .global(qos: .utility))
        let debounce = Debouncer(delay: 0.3)
        source.setEventHandler { debounce.call { Task { @MainActor in onChange() } } }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }
}

final class Debouncer: Sendable {
    private let delay: TimeInterval
    /// Each call makes the earlier ones stale; only the latest still runs after the delay.
    private let latest = OSAllocatedUnfairLock(initialState: 0)

    init(delay: TimeInterval) { self.delay = delay }

    func call(_ action: @escaping @Sendable () -> Void) {
        let mine = latest.withLock { $0 += 1; return $0 }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [latest] in
            if latest.withLock({ $0 }) == mine { action() }
        }
    }
}
