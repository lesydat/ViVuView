import Foundation

/// The order Finder shows a folder's files in, read from Finder's own records (docs/TECH_SPEC.md §5.1): the folder's
/// view options in the `.DS_Store` of the folder above it (older Finders: in the folder's own, under "."), or
/// Finder's default view options when the folder has none. Nil when there is no order ViVuView can follow: icons
/// arranged by hand, or a sort key it does not read (tags, date last opened…). Blocking: call off the main thread.
public enum FinderOrder {
    /// The codes of a folder's view options in a `.DS_Store`.
    static let viewCodes: Set<String> = ["vstl", "lsvC", "lsvP", "lsvp", "icvp", "glvp", "GRP0"]

    public static func order(for folder: URL) -> FolderOrder? {
        order(records: records(for: folder), defaults: Defaults.read())
    }

    /// The folder's view options: those in the parent's `.DS_Store` win over those in its own.
    static func records(for folder: URL) -> [String: DSStore.Value] {
        let folder = folder.standardizedFileURL
        var result: [String: DSStore.Value] = [:]
        if let own = try? DSStore(contentsOf: folder.appendingPathComponent(".DS_Store")) {
            result = own.values(for: ".").filter { viewCodes.contains($0.key) }
        }
        let parent = folder.deletingLastPathComponent()
        if parent.path != folder.path, let store = try? DSStore(contentsOf: parent.appendingPathComponent(".DS_Store")) {
            for (code, value) in store.values(for: folder.lastPathComponent) where viewCodes.contains(code) {
                result[code] = value
            }
        }
        return result
    }

    /// Finder's default view options (`com.apple.finder`), for folders that keep none of their own.
    struct Defaults {
        var viewStyle: String?
        var list: [String: Any]?
        var iconArrange: String?
        var galleryArrange: String?
        var columnArrange: String?
        var groupBy: String?

        static func read() -> Defaults {
            func value(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, "com.apple.finder" as CFString) }
            let standard = value("StandardViewSettings") as? [String: Any]
            let options = (value("StandardViewOptions") as? [String: Any])?["ColumnViewOptions"] as? [String: Any]
            return Defaults(viewStyle: value("FXPreferredViewStyle") as? String,
                            list: (standard?["ExtendedListViewSettingsV2"] ?? standard?["ListViewSettings"]) as? [String: Any],
                            iconArrange: (standard?["IconViewSettings"] as? [String: Any])?["arrangeBy"] as? String,
                            galleryArrange: (standard?["GalleryViewSettings"] as? [String: Any])?["arrangeBy"] as? String,
                            columnArrange: options?["ArrangeBy"] as? String,
                            groupBy: standard?["GroupBy"] as? String)
        }
    }

    static func order(records: [String: DSStore.Value], defaults: Defaults) -> FolderOrder? {
        let group = records["GRP0"]?.string ?? defaults.groupBy
        let order: FolderOrder?
        // Finder opens a folder with no view style of its own in the preferred one; out of the box that is icons.
        switch records["vstl"]?.string ?? defaults.viewStyle ?? "icnv" {
        case "Nlsv", "Flwv":
            // lsvC is what current Finders write; lsvP and lsvp linger from older ones and may be stale.
            let list = records["lsvC"]?.propertyList ?? records["lsvP"]?.propertyList ?? records["lsvp"]?.propertyList
                ?? defaults.list
            order = list.flatMap(listOrder)
        case "icnv":
            order = arranged(records["icvp"]?.propertyList?["arrangeBy"] as? String ?? defaults.iconArrange)
        case "glyv":
            order = arranged(records["glvp"]?.propertyList?["arrangeBy"] as? String ?? defaults.galleryArrange)
        case "clmv":
            order = columnArranged(defaults.columnArrange)
        default:
            order = nil
        }
        guard var order else { return nil }
        order.group = Self.group(group)
        return order
    }

    static func key(_ identifier: String) -> FolderSort? {
        switch identifier {
        case "name": .name
        case "dateModified": .modified
        case "dateCreated": .captured
        case "size": .size
        case "dateAdded": .added
        case "kind": .kind
        default: nil
        }
    }

    /// The way Finder first sorts a column, and always sorts icons and the gallery: names and kinds A–Z, dates
    /// newest first, sizes largest first.
    static func naturalAscending(_ key: FolderSort) -> Bool { key == .name || key == .kind }

    /// List view: the sort column and the direction that column was last clicked to. `columns` is an array of
    /// {identifier, ascending} in current Finders, a dictionary by identifier in older ones.
    static func listOrder(_ list: [String: Any]) -> FolderOrder? {
        guard let column = list["sortColumn"] as? String, let key = key(column) else { return nil }
        var ascending: Bool?
        if let columns = list["columns"] as? [[String: Any]] {
            ascending = columns.first { $0["identifier"] as? String == column }?["ascending"] as? Bool
        } else if let columns = list["columns"] as? [String: Any] {
            ascending = (columns[column] as? [String: Any])?["ascending"] as? Bool
        }
        return FolderOrder(key: key, ascending: ascending ?? naturalAscending(key))
    }

    /// Icon and gallery view: "Sort By". "none" and "grid" are icons placed by hand.
    static func arranged(_ arrangeBy: String?) -> FolderOrder? {
        guard let arrangeBy, let key = key(arrangeBy) else { return nil }
        return FolderOrder(key: key, ascending: naturalAscending(key))
    }

    /// Column view: one "Sort By" for every folder, as a four-character code.
    static func columnArranged(_ code: String?) -> FolderOrder? {
        let key: FolderSort? = switch code {
        case "dnam": .name
        case "kipl": .kind
        case "modd": .modified
        case "ascd": .captured
        default: nil
        }
        return key.map { FolderOrder(key: $0, ascending: naturalAscending($0)) }
    }

    /// "Group By" as Finder writes it. The groups ViVuView does not follow (name, size, tags, application, date last
    /// opened) are left out: the files keep Finder's sort order, only not gathered into those groups.
    static func group(_ name: String?) -> FolderGroup {
        switch name {
        case "Kind": .kind
        case "Date Added": .added
        case "Date Modified": .modified
        case "Date Created": .captured
        default: .none
        }
    }
}
