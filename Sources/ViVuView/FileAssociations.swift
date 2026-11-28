import AppKit
import UniformTypeIdentifiers
import ViVuCore

/// Which formats open with ViVuView when double-clicked in Finder (docs/UI_SPEC.md §10.1, TECH_SPEC §9.1).
/// The checkboxes reflect the system's real defaults, read each time; nothing is stored except the app that
/// had a type before ViVuView claimed it, so unticking can give it back. Launch Services is queried off the
/// main thread; the logic lives in `FileAssociationRunner` (ViVuCore, tested with a fake system).
@MainActor @Observable
final class FileAssociations {
    struct Row: Identifiable {
        let format: ImageFormat
        var ours: Bool
        var handlerName: String
        var id: String { format.id }
    }

    private(set) var rows: [Row] = []
    private(set) var busy = false
    var message = ""
    @ObservationIgnored private let system: WorkspaceAssociations
    @ObservationIgnored let ourPath = Bundle.main.bundleURL.standardizedFileURL.path
    @ObservationIgnored private var refreshGeneration = 0

    init(defaultsSuite: String? = nil) { system = WorkspaceAssociations(defaultsSuite: defaultsSuite) }

    /// Linking only makes sense from a packaged app at a stable place (not the build folder).
    var canAssociate: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && !ourPath.contains("/build/") && !ourPath.contains("/.build/")
    }

    func refresh() {
        refreshGeneration += 1
        let generation = refreshGeneration
        Task {
            let rows = await Self.readRows(ours: ourPath, system: system)
            guard generation == refreshGeneration else { return }
            self.rows = rows
        }
    }

    private nonisolated static func readRows(ours: String, system: WorkspaceAssociations) async -> [Row] {
        await Task.detached(priority: .userInitiated) {
            let statuses = FileAssociationRunner.status(of: FormatCatalog.all, ours: ours, system: system)
            return zip(FormatCatalog.all, statuses).map { format, status in
                let name = status.handlerPath.map {
                    FileManager.default.displayName(atPath: $0).replacingOccurrences(of: ".app", with: "")
                } ?? "—"
                return Row(format: format, ours: status.ours, handlerName: name)
            }
        }.value
    }

    func set(_ formats: [ImageFormat], on: Bool) async {
        guard canAssociate else {
            message = String(localized: "formats.moveToApplications", defaultValue: "Move ViVuView to the Applications folder before associating formats.")
            return
        }
        busy = true
        defer { busy = false }
        let ownedNow = Set(rows.filter(\.ours).flatMap(\.format.utis))
        let ours = ourPath, system = system
        let failures = await Task.detached(priority: .userInitiated) {
            await FileAssociationRunner.apply(formats, on: on, ownedNow: ownedNow, ours: ours, system: system)
        }.value
        message = failures == 0 ? "" : String(localized: "formats.failures", defaultValue: "\(failures) types could not be changed (the system dialog may have been declined).")
        refreshGeneration += 1
        rows = await Self.readRows(ours: ourPath, system: system)
    }
}

/// `FileAssociationSystem` through Launch Services (NSWorkspace) and UserDefaults.
struct WorkspaceAssociations: FileAssociationSystem {
    /// nil = the standard defaults; scripts and tests use a throwaway suite.
    let defaultsSuite: String?

    private var defaults: UserDefaults { defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    func isDeclared(_ uti: String) -> Bool { UTType(uti)?.isDeclared == true }

    func defaultApp(for uti: String) -> String? {
        UTType(uti).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }?.standardizedFileURL.path
    }

    func setDefaultApp(_ appPath: String, for uti: String) async throws {
        guard let type = UTType(uti) else { return }
        try await NSWorkspace.shared.setDefaultApplication(at: URL(fileURLWithPath: appPath), toOpen: type)
    }

    func appExists(at path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func rememberedApp(for uti: String) -> String? { defaults.string(forKey: "previousHandler.\(uti)") }

    func remember(_ appPath: String?, for uti: String) {
        if let appPath { defaults.set(appPath, forKey: "previousHandler.\(uti)") } else {
            defaults.removeObject(forKey: "previousHandler.\(uti)")
        }
    }
}
