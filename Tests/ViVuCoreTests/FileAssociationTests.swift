import Foundation
import os
import Testing
@testable import ViVuCore

/// A pretend Launch Services: default apps, installed apps and remembered handlers in memory.
final class FakeAssociationSystem: FileAssociationSystem {
    struct State {
        var declared: Set<String> = []
        var defaults: [String: String] = [:]
        var installed: Set<String> = []
        var remembered: [String: String] = [:]
        var refusing: Set<String> = []
        var calls: [String] = []
    }

    let state: OSAllocatedUnfairLock<State>

    init(_ state: State) { self.state = OSAllocatedUnfairLock(initialState: state) }

    var snapshot: State { state.withLock { $0 } }

    func isDeclared(_ uti: String) -> Bool { state.withLock { $0.declared.contains(uti) } }
    func defaultApp(for uti: String) -> String? { state.withLock { $0.defaults[uti] } }
    func setDefaultApp(_ appPath: String, for uti: String) async throws {
        try state.withLock {
            $0.calls.append("\(uti)→\(appPath)")
            if $0.refusing.contains(uti) { throw CancellationError() }
            $0.defaults[uti] = appPath
        }
    }
    func appExists(at path: String) -> Bool { state.withLock { $0.installed.contains(path) } }
    func rememberedApp(for uti: String) -> String? { state.withLock { $0.remembered[uti] } }
    func remember(_ appPath: String?, for uti: String) { state.withLock { $0.remembered[uti] = appPath } }
}

@Suite struct FileAssociationTests {
    static let ours = "/Applications/ViVuView.app"
    static let pixea = "/Applications/Pixea.app"
    static let preview = FileAssociationPlanner.previewBundlePath
    static let jpeg = ImageFormat(id: "jpeg", name: "JPEG", group: .common, utis: ["public.jpeg"], extensions: ["jpg"])
    static let psd = ImageFormat(id: "psd", name: "PSD", group: .special,
                                 utis: ["com.adobe.photoshop-image", "com.example.unknown"], extensions: ["psd"])

    @Test func claimRemembersAndUntickGivesBack() async {
        let system = FakeAssociationSystem(.init(declared: ["public.jpeg"], defaults: ["public.jpeg": Self.pixea],
                                                 installed: [Self.pixea, Self.preview]))
        #expect(await FileAssociationRunner.apply([Self.jpeg], on: true, ownedNow: [], ours: Self.ours, system: system) == 0)
        #expect(system.snapshot.defaults["public.jpeg"] == Self.ours)
        #expect(system.snapshot.remembered["public.jpeg"] == Self.pixea)
        #expect(FileAssociationRunner.status(of: [Self.jpeg], ours: Self.ours, system: system).first?.ours == true)
        let failures = await FileAssociationRunner.apply([Self.jpeg], on: false, ownedNow: ["public.jpeg"], ours: Self.ours,
                                                         system: system)
        #expect(failures == 0)
        #expect(system.snapshot.defaults["public.jpeg"] == Self.pixea)
        #expect(system.snapshot.remembered["public.jpeg"] == nil)
    }

    /// The app that had the type was uninstalled after ViVuView claimed it: the type goes to Preview instead of
    /// failing on every try.
    @Test func removedPreviousAppFallsBackToPreview() async {
        let system = FakeAssociationSystem(.init(declared: ["public.jpeg"], defaults: ["public.jpeg": Self.ours],
                                                 installed: [Self.preview], remembered: ["public.jpeg": Self.pixea]))
        let failures = await FileAssociationRunner.apply([Self.jpeg], on: false, ownedNow: ["public.jpeg"], ours: Self.ours,
                                                         system: system)
        #expect(failures == 0)
        #expect(system.snapshot.calls == ["public.jpeg→\(Self.preview)"])
        #expect(system.snapshot.defaults["public.jpeg"] == Self.preview)
    }

    /// Types the system does not know are skipped, both when reading and when changing.
    @Test func unknownTypesAreSkipped() async {
        let system = FakeAssociationSystem(.init(declared: ["com.adobe.photoshop-image"],
                                                 defaults: ["com.adobe.photoshop-image": Self.ours]))
        let status = FileAssociationRunner.status(of: [Self.psd], ours: Self.ours, system: system)
        #expect(status == [.init(formatID: "psd", ours: true, handlerPath: Self.ours)])
        _ = await FileAssociationRunner.apply([Self.psd], on: true, ownedNow: [], ours: Self.ours, system: system)
        #expect(system.snapshot.calls.isEmpty)
    }

    /// A refusal (the user declined the system dialog) counts as a failure and changes nothing else.
    @Test func refusalsAreCounted() async {
        let system = FakeAssociationSystem(.init(declared: ["public.jpeg", "com.adobe.photoshop-image"],
                                                 defaults: ["public.jpeg": Self.preview], refusing: ["public.jpeg"]))
        let failures = await FileAssociationRunner.apply([Self.jpeg, Self.psd], on: true, ownedNow: [], ours: Self.ours,
                                                         system: system)
        #expect(failures == 1)
        #expect(system.snapshot.defaults["public.jpeg"] == Self.preview)
        #expect(system.snapshot.defaults["com.adobe.photoshop-image"] == Self.ours)
    }
}
