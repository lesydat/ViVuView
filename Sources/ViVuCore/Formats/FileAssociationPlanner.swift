import Foundation

/// What to change so the chosen formats open with ViVuView and the others go back to their previous apps
/// (docs/TECH_SPEC.md §9.1). Pure logic; `FileAssociationRunner` performs the steps through a
/// `FileAssociationSystem` (NSWorkspace in the app, a fake in tests).
public enum FileAssociationPlanner {
    public enum Step: Equatable, Sendable {
        /// Make ViVuView the default for `uti`, remembering `previous` (the app that had it) when known.
        case claim(uti: String, previous: String?)
        /// Give `uti` back to `to` (the remembered app, or Preview).
        case release(uti: String, to: String)
    }

    public static let previewBundlePath = "/System/Applications/Preview.app"

    /// - Parameters:
    ///   - current: default app path per UTI right now (nil when none).
    ///   - ours: ViVuView's app path.
    ///   - wanted: UTIs that should open with ViVuView.
    ///   - remembered: app paths saved when ViVuView claimed a UTI earlier (only apps still installed).
    public static func plan(utis: [String], current: [String: String?], ours: String, wanted: Set<String>,
                            remembered: [String: String]) -> [Step] {
        var steps: [Step] = []
        for uti in utis {
            let owner = current[uti] ?? nil
            let isOurs = owner == ours
            if wanted.contains(uti) && !isOurs {
                steps.append(.claim(uti: uti, previous: owner))
            } else if !wanted.contains(uti) && isOurs {
                let back = remembered[uti].flatMap { $0 == ours ? nil : $0 } ?? previewBundlePath
                steps.append(.release(uti: uti, to: back))
            }
        }
        return steps
    }
}

/// What the association code needs from the system. Blocking calls; the app runs them off the main thread.
public protocol FileAssociationSystem: Sendable {
    /// The system knows this type (an unknown one cannot be associated and is skipped).
    func isDeclared(_ uti: String) -> Bool
    /// Path of the app that opens `uti` by default, nil when none.
    func defaultApp(for uti: String) -> String?
    func setDefaultApp(_ appPath: String, for uti: String) async throws
    func appExists(at path: String) -> Bool
    /// The app that had `uti` before ViVuView claimed it.
    func rememberedApp(for uti: String) -> String?
    func remember(_ appPath: String?, for uti: String)
}

/// Reads and changes the default apps of the formats in `FormatCatalog` (docs/TECH_SPEC.md §9.1).
public enum FileAssociationRunner {
    public struct Status: Sendable, Equatable {
        public let formatID: String
        /// Every known type of the format opens with ViVuView.
        public let ours: Bool
        /// The app that opens the format's first known type, if any.
        public let handlerPath: String?
    }

    public static func status(of formats: [ImageFormat], ours: String, system: some FileAssociationSystem) -> [Status] {
        formats.map { format in
            let handlers = format.utis.filter(system.isDeclared).map(system.defaultApp(for:))
            return Status(formatID: format.id, ours: !handlers.isEmpty && handlers.allSatisfy { $0 == ours },
                          handlerPath: handlers.compactMap { $0 }.first)
        }
    }

    /// Claims (`on`) or gives back the types of `formats`. `ownedNow` are the UTIs that open with ViVuView now.
    /// Returns how many types could not be changed (the system may ask the user, who can decline).
    public static func apply(_ formats: [ImageFormat], on: Bool, ownedNow: Set<String>, ours: String,
                             system: some FileAssociationSystem) async -> Int {
        let utis = formats.flatMap(\.utis).filter(system.isDeclared)
        var current: [String: String?] = [:]
        for uti in utis { current[uti] = system.defaultApp(for: uti) }
        let wanted = on ? ownedNow.union(utis) : ownedNow.subtracting(utis)
        // An app remembered at claim time may have been removed since: giving the type back to it would fail on
        // every try, so those go to Preview (docs/UI_SPEC.md §10.1).
        var remembered: [String: String] = [:]
        for uti in utis {
            if let path = system.rememberedApp(for: uti), system.appExists(at: path) { remembered[uti] = path }
        }
        var failures = 0
        for step in FileAssociationPlanner.plan(utis: utis, current: current, ours: ours, wanted: wanted, remembered: remembered) {
            do {
                switch step {
                case .claim(let uti, let previous):
                    if let previous { system.remember(previous, for: uti) }
                    try await system.setDefaultApp(ours, for: uti)
                case .release(let uti, let to):
                    try await system.setDefaultApp(to, for: uti)
                    system.remember(nil, for: uti)
                }
            } catch {
                failures += 1
            }
        }
        return failures
    }
}
