import AppKit
import QuartzCore
import ViVuCore

/// In-app benchmarks (docs/TECH_SPEC.md §11.2). Times run from the command to the moment a frame showing
/// the new image is presented on screen (`MTLDrawable.addPresentedHandler`).
///
///   --bench-navigate <folder> [--count N]   browse the folder in three rhythms, print p50/p95/max
///   --bench-tap <folder> [--interval ms] [--settle s]
///                                           tap → (with the transition) every `interval` ms once, `settle` s after the
///                                           first image: per tap how late it ran and its first frame; main-thread stalls
///   --bench-open <file>                     time from process start to first and to sharp frame
///   --bench-idle <file>                     CPU use while showing a still image for 10 s
///   --bench-zoom <file> [--wait s]          large image: detail ready, 100% sharp and fully tiled (after `wait` s
///                                           at fit), the same after a pan
///   --bench-pan <file> [--zoom pct] [--speed pt/s] [--hold s] [--repeat N]
///                                           SVG zoomed in: trackpad-like pans (finger down for `hold` seconds, then
///                                           momentum), how much of the view is sharp during the motion and how long
///                                           until all of it is after it
@MainActor
final class BenchRunner {
    private let viewer: ViewerController
    private var frames: [Int: (url: URL?, sharp: Bool)] = [:]
    private var pending: [(id: UUID, url: URL, sharp: Bool)] = []
    private var results: [UUID: CFTimeInterval] = [:]
    /// First presentation of each image (any stage, sharp), for --bench-open.
    private var firstSeen: [URL: (any: CFTimeInterval?, sharp: CFTimeInterval?)] = [:]
    /// --bench-pan: share of the view drawn sharp in each rendered frame, with its time.
    private var coverageProbe: [(time: CFTimeInterval, coverage: Double)]?

    init(viewer: ViewerController) {
        self.viewer = viewer
        let original = viewer.metalView.sceneProvider
        viewer.metalView.sceneProvider = { [weak self, weak viewer] size in
            guard let viewer else { return [] }
            let url = viewer.nav.shownURL
            let sharp = url.flatMap { viewer.nav.slots[$0]?.screen?.texture } === viewer.texture?.texture && viewer.texture != nil
            self?.frames[viewer.metalView.frameNumber] = (url, sharp)
            let quads = original?(size) ?? []
            if self?.coverageProbe != nil {
                self?.coverageProbe?.append((CACurrentMediaTime(), viewer.vectorSharpCoverage(viewSize: size)))
            }
            return quads
        }
        viewer.metalView.onPresented = { [weak self] frame, time in self?.presented(frame: frame, time: time) }
    }

    private func presented(frame: Int, time: CFTimeInterval) {
        if ProcessInfo.processInfo.environment["VIVU_BENCH_DEBUG"] != nil {
            print("presented frame \(frame) at \(time) info \(String(describing: frames[frame]))")
        }
        guard time > 0 else { return }
        guard let info = frames.removeValue(forKey: frame) else { return }
        if let url = info.url {
            var seen = firstSeen[url] ?? (nil, nil)
            if seen.any == nil { seen.any = time }
            if info.sharp && seen.sharp == nil { seen.sharp = time }
            firstSeen[url] = seen
        }
        pending.removeAll { waiter in
            guard info.url == waiter.url, info.sharp || !waiter.sharp else { return false }
            results[waiter.id] = time
            return true
        }
    }

    /// Registers interest in the first presented frame showing `url` (sharp if asked). Register before
    /// triggering the change, so a frame presented right away is not missed.
    private func expect(_ url: URL, sharp: Bool) -> UUID {
        let id = UUID()
        pending.append((id, url, sharp))
        return id
    }

    /// Presentation time for an `expect`, or nil after `timeout` seconds.
    private func wait(_ id: UUID, timeout: Double = 10) async -> CFTimeInterval? {
        let deadline = CACurrentMediaTime() + timeout
        while CACurrentMediaTime() < deadline {
            if let time = results.removeValue(forKey: id) { return time }
            try? await Task.sleep(for: .milliseconds(1))
        }
        pending.removeAll { $0.id == id }
        return nil
    }

    static func stats(_ ms: [Double]) -> String {
        guard !ms.isEmpty else { return "n=0" }
        let s = ms.sorted()
        func p(_ q: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * q))] }
        return String(format: "n=%d p50=%.1fms p95=%.1fms max=%.1fms", s.count, p(0.5), p(0.95), s.last!)
    }

    func run(arguments: [String]) async {
        // Measure decode-and-show latency, not the deliberate transition animation.
        viewer.settings.transition = .none
        if let folder = AppDelegate.value(after: "--bench-tap", in: arguments) {
            await tap(folder: URL(fileURLWithPath: folder),
                      interval: AppDelegate.value(after: "--interval", in: arguments).flatMap(Double.init) ?? 250,
                      settle: AppDelegate.value(after: "--settle", in: arguments).flatMap(Double.init) ?? 1)
        } else if let folder = AppDelegate.value(after: "--bench-navigate", in: arguments) {
            let count = AppDelegate.value(after: "--count", in: arguments).flatMap(Int.init) ?? 300
            await navigate(folder: URL(fileURLWithPath: folder), count: count)
        } else if let file = AppDelegate.value(after: "--bench-open", in: arguments) {
            await openTiming(URL(fileURLWithPath: file))
        } else if let file = AppDelegate.value(after: "--bench-zoom", in: arguments) {
            await zoomTiming(URL(fileURLWithPath: file), wait: AppDelegate.value(after: "--wait", in: arguments).flatMap(Double.init) ?? 0)
        } else if let file = AppDelegate.value(after: "--bench-idle", in: arguments) {
            await idle(URL(fileURLWithPath: file))
        } else if let file = AppDelegate.value(after: "--bench-pan", in: arguments) {
            await panTiming(URL(fileURLWithPath: file),
                            zoomPercent: AppDelegate.value(after: "--zoom", in: arguments).flatMap(Double.init) ?? 100,
                            speed: AppDelegate.value(after: "--speed", in: arguments).flatMap(Double.init) ?? 1200,
                            hold: AppDelegate.value(after: "--hold", in: arguments).flatMap(Double.init) ?? 0.25,
                            repeats: AppDelegate.value(after: "--repeat", in: arguments).flatMap(Int.init) ?? 3)
        }
        NSApp.terminate(nil)
    }

    private func navigate(folder: URL, count: Int) async {
        guard let entries = try? FolderIndex.scan(folder, sort: .name, ascending: true), entries.count > 10 else {
            print("bench-navigate: need a folder with more than 10 images"); return
        }
        print("bench-navigate: \(folder.path) (\(entries.count) images), preload \(viewer.settings.preloadEachSide) per side")
        viewer.open(entries[0].url)
        await viewer.waitForLoad()
        try? await Task.sleep(for: .seconds(1))
        let steps = max(1, min(count, entries.count - 1))
        let start = MemoryFootprint.current()

        // A. Browsing at a reading pace: each step waits until the next neighbour is ready.
        for round in 1...2 {
            viewer.go(to: 0, direction: 1)
            await viewer.waitForLoad()
            try? await Task.sleep(for: .milliseconds(500))
            var first: [Double] = [], sharpTimes: [Double] = []
            for i in 1...steps {
                await waitNeighbourReady(entries, i)
                let url = entries[i].url
                let anyFrame = expect(url, sharp: false), sharpFrame = expect(url, sharp: true)
                let t0 = CACurrentMediaTime()
                viewer.perform(.next)
                if let t = await wait(anyFrame) { first.append((t - t0) * 1000) }
                if let t = await wait(sharpFrame) { sharpTimes.append((t - t0) * 1000) }
            }
            print("A\(round) paced, preloaded   first frame: \(Self.stats(first))")
            print("A\(round) paced, preloaded   sharp:       \(Self.stats(sharpTimes))")
            print("A\(round) footprint after round: \(MemoryFootprint.megabytes(MemoryFootprint.current())) (start \(MemoryFootprint.megabytes(start)))")
        }

        // B. As fast as the images can be shown: next as soon as the previous one is sharp.
        viewer.go(to: 0, direction: 1)
        await viewer.waitForLoad()
        try? await Task.sleep(for: .milliseconds(500))
        var cold: [Double] = []
        for i in 1...min(steps, 100) {
            let url = entries[i].url
            let sharpFrame = expect(url, sharp: true)
            let t0 = CACurrentMediaTime()
            viewer.perform(.next)
            if let t = await wait(sharpFrame) { cold.append((t - t0) * 1000) }
        }
        print("B  back-to-back, sharp:        \(Self.stats(cold))")

        // C. Key repeat (30 Hz): never waits. Each step's image should appear within one frame if it was
        // preloaded; images not decoded in time are skipped over (the old picture stays), which is allowed.
        viewer.go(to: 0, direction: 1)
        await viewer.waitForLoad()
        try? await Task.sleep(for: .milliseconds(500))
        let repeats = min(steps, 120)
        var ids: [(UUID, CFTimeInterval)] = []
        let cStart = CACurrentMediaTime()
        for i in 1...repeats {
            let id = expect(entries[i].url, sharp: false)
            ids.append((id, CACurrentMediaTime()))
            viewer.perform(.next)
            try? await Task.sleep(for: .milliseconds(33))
        }
        let elapsed = CACurrentMediaTime() - cStart
        try? await Task.sleep(for: .milliseconds(300))
        var latencies: [Double] = []
        for (id, t0) in ids {
            if let t = results.removeValue(forKey: id) { latencies.append((t - t0) * 1000) }
        }
        pending.removeAll()
        let overFrame = latencies.filter { $0 > 1000.0 / 60 }.count
        let queued = viewer.nav.slots.values.filter { $0.ticket != nil }.count
        print(String(format: "C  key repeat 30 Hz: %d steps in %.2fs; shown %d, skipped %d; slower than one 60 Hz frame: %d",
                     repeats, elapsed, latencies.count, repeats - latencies.count, overFrame))
        print("C  key repeat latency:         \(Self.stats(latencies)); decodes queued at end: \(queued)")
        print("footprint end: \(MemoryFootprint.megabytes(MemoryFootprint.current()))")
    }

    /// Taps → through the folder every `interval` ms (with the transition, like a key press that is not a repeat):
    /// how late each tap ran on the main thread, when its image first showed, and main-thread stalls.
    private func tap(folder: URL, interval: Double, settle: Double) async {
        guard let entries = try? FolderIndex.scan(folder, sort: .name, ascending: true), entries.count > 1 else { return }
        viewer.settings.transition = .slideFade
        viewer.open(entries[0].url)
        await viewer.waitForLoad()
        try? await Task.sleep(for: .seconds(settle))
        let monitor = StallMonitor()
        monitor.start()
        let start = CACurrentMediaTime()
        var steps: [(name: String, planned: CFTimeInterval, ran: CFTimeInterval, id: UUID, index: Int?)] = []
        for (i, entry) in entries.enumerated().dropFirst() {
            let planned = start + Double(i - 1) * interval / 1000
            let wait = planned - CACurrentMediaTime()
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            let id = expect(entry.url, sharp: false)
            let ran = CACurrentMediaTime()
            viewer.navigate(by: 1, animated: true)
            steps.append((entry.url.lastPathComponent, planned, ran, id, viewer.nav.index))
        }
        try? await Task.sleep(for: .seconds(8))
        monitor.stop()
        for step in steps {
            let shown = results.removeValue(forKey: step.id).map { String(format: "%6.0f ms", ($0 - step.ran) * 1000) } ?? " skipped"
            print(String(format: "t=%6.0f  late %5.0f ms  index %@  first frame %@  %@", (step.ran - start) * 1000,
                         (step.ran - step.planned) * 1000, step.index.map(String.init) ?? "-", shown, step.name))
        }
        for stall in monitor.stalls { print(String(format: "main thread stall %5.0f ms ending at t=%6.0f", stall.ms, (stall.at - start) * 1000)) }
    }

    private func waitNeighbourReady(_ entries: [FolderEntry], _ i: Int) async {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if viewer.nav.slots[entries[i].url]?.isDone == true { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func openTiming(_ url: URL) async {
        // The app was launched with the file; time from process start.
        func seen() -> (any: CFTimeInterval?, sharp: CFTimeInterval?)? { firstSeen.first { $0.key.path == url.path }?.value }
        let deadline = CACurrentMediaTime() + 30
        while seen()?.sharp == nil && CACurrentMediaTime() < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        let first = seen()?.any, sharp = seen()?.sharp
        let base = launchUptime
        func ms(_ t: CFTimeInterval?) -> String { t.map { String(format: "%.0f ms", ($0 - base) * 1000) } ?? "timeout" }
        print("bench-open: \(url.lastPathComponent) first frame \(ms(first)), sharp \(ms(sharp)) after process start; "
              + "footprint \(MemoryFootprint.megabytes(MemoryFootprint.current()))")
    }

    /// SVG panned like a trackpad fling: events at `speed` points/s for `hold` seconds (finger down), then momentum
    /// events shrinking by 8% each, all at 60 Hz. Prints how much of the view was sharp while it moved and how long
    /// until all of it was.
    private func panTiming(_ url: URL, zoomPercent: Double, speed: Double, hold: Double, repeats: Int) async {
        await viewer.waitForLoad()
        guard viewer.meta?.isVector == true else { print("bench-pan: not an SVG"); return }
        let probe = { [weak self] () -> [(time: CFTimeInterval, coverage: Double)] in self?.coverageProbe ?? [] }
        func coverageNow() -> Double { viewer.vectorSharpCoverage(viewSize: viewer.viewSize) }
        /// Waits until the view is fully sharp; returns when, or nil after `timeout` s.
        func settle(timeout: Double = 15) async -> CFTimeInterval? {
            let deadline = CACurrentMediaTime() + timeout
            while CACurrentMediaTime() < deadline {
                try? await Task.sleep(for: .milliseconds(4))
                if coverageNow() >= 0.999 { return CACurrentMediaTime() }
            }
            return nil
        }
        try? await Task.sleep(for: .milliseconds(300))
        let z0 = CACurrentMediaTime()
        viewer.zoom(to: viewer.unitScale * zoomPercent / 100, flash: false)
        let zoomed = await settle()
        print(String(format: "bench-pan: %@ zoom %.0f%%: sharp after %@", url.lastPathComponent, zoomPercent,
                     zoomed.map { String(format: "%.0f ms", ($0 - z0) * 1000) } ?? "timeout"))
        let backing = viewer.metalView.backingScale
        for run in 0..<repeats {
            // Somewhere not drawn yet: 2.5 views away, a different direction each run.
            let angle = Double(run) * .pi / 2 + 0.6
            let jump = CGVector(dx: cos(angle) * viewer.viewSize.width * 2.5, dy: sin(angle) * viewer.viewSize.height * 2.5)
            viewer.pan(by: jump)
            _ = await settle()
            try? await Task.sleep(for: .milliseconds(300))
            let direction = CGVector(dx: -cos(angle + .pi / 3), dy: -sin(angle + .pi / 3))
            var deltas: [(Double, Bool)] = Array(repeating: (speed / 60, false), count: max(1, Int((hold * 60).rounded())))
            var d = speed / 60
            while d * 0.92 >= 0.5 { d *= 0.92; deltas.append((d, true)) }
            coverageProbe = []
            let t0 = CACurrentMediaTime()
            var fingerUp = t0
            var late: [Double] = []
            for (k, (step, momentum)) in deltas.enumerated() {
                let due = t0 + Double(k) / 60
                let wait = due - CACurrentMediaTime()
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                late.append(max(0, CACurrentMediaTime() - due) * 1000)
                if momentum && fingerUp == t0 { fingerUp = CACurrentMediaTime() }
                viewer.benchPan(by: CGVector(dx: direction.dx * step * backing, dy: direction.dy * step * backing), momentum: momentum)
            }
            let lastEvent = CACurrentMediaTime()
            let sharpAt = await settle(timeout: 10)
            let samples = probe().filter { $0.time >= t0 && $0.time <= lastEvent }
            coverageProbe = nil
            var weighted = 0.0, span = 0.0, worst = 0.0, unsharpSince: CFTimeInterval?
            for (i, sample) in samples.enumerated() {
                let next = i + 1 < samples.count ? samples[i + 1].time : lastEvent
                weighted += sample.coverage * (next - sample.time)
                span += next - sample.time
                if sample.coverage < 0.999 {
                    if unsharpSince == nil { unsharpSince = sample.time }
                    worst = max(worst, next - unsharpSince!)
                } else { unsharpSince = nil }
            }
            let sharpFrames = samples.filter { $0.coverage >= 0.999 }.count
            func ms(_ t: CFTimeInterval?, from: CFTimeInterval) -> String { t.map { String(format: "%.0f ms", ($0 - from) * 1000) } ?? "timeout" }
            print(String(format: "bench-pan run %d: %d events (%d momentum) over %.2f s | moving: sharp frames %d/%d, view sharp %.0f%% of the time, longest blur %.0f ms | last event→sharp %@, finger up→sharp %@ | events late p95 %.1f ms | %@ | footprint %@",
                         run + 1, deltas.count, deltas.filter(\.1).count, lastEvent - t0, sharpFrames, samples.count,
                         span > 0 ? weighted / span * 100 : 0, worst * 1000, ms(sharpAt, from: lastEvent), ms(sharpAt, from: fingerUp),
                         late.sorted()[min(late.count - 1, late.count * 95 / 100)], viewer.vectorBenchCounters,
                         MemoryFootprint.megabytes(MemoryFootprint.current())))
        }
    }

    /// Large image: time until full-resolution detail is ready, then until a 100% view is fully tiled (after looking
    /// at the fitted picture for `wait` seconds), then after a pan. Peak footprint over the whole run.
    private func zoomTiming(_ url: URL, wait: Double) async {
        let t0 = CACurrentMediaTime()
        var peak = MemoryFootprint.current()
        func sample() { peak = max(peak, MemoryFootprint.current()) }
        await viewer.waitForLoad()
        let shown = CACurrentMediaTime()
        while viewer.detail.source == nil && viewer.detail.tier != .single && CACurrentMediaTime() - t0 < 60 {
            sample()
            try? await Task.sleep(for: .milliseconds(5))
        }
        let ready = CACurrentMediaTime()
        // SVG: sharp on screen (its own tiles, or a whole-document drawing big enough) and nothing being drawn. The view
        // is sharp before the tiles around it (drawn ahead for panning) are done: both times are printed.
        func vectorSharp() -> Bool { viewer.vectorSharpCoverage(viewSize: viewer.viewSize) >= 0.999 }
        func tilesDone() -> Bool {
            guard viewer.meta?.isVector == true else { return viewer.detail.pending.isEmpty }
            return vectorSharp() && !viewer.detail.vector.isBusy && viewer.detail.fullTicket == nil
        }
        func sharp() -> Bool { viewer.meta?.isVector == true ? vectorSharp() : tilesDone() }
        /// Waits until done (first look after `first` ms); returns when the view was first sharp and when everything
        /// was drawn.
        func settle(first: Int) async -> (sharp: CFTimeInterval, done: CFTimeInterval) {
            let start = CACurrentMediaTime()
            var sharpAt: CFTimeInterval?
            try? await Task.sleep(for: .milliseconds(first))
            while !tilesDone() && CACurrentMediaTime() - start < 20 {
                sample()
                if sharpAt == nil && sharp() { sharpAt = CACurrentMediaTime() }
                try? await Task.sleep(for: .milliseconds(2))
            }
            let done = CACurrentMediaTime()
            return (sharpAt ?? done, done)
        }
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        viewer.perform(.actualSize)
        let z0 = CACurrentMediaTime()
        let zoomed = await settle(first: 20)
        viewer.pan(by: CGVector(dx: -viewer.viewSize.width * 0.8, dy: -viewer.viewSize.height * 0.5))
        let p0 = CACurrentMediaTime()
        let panned = await settle(first: 5)
        sample()
        print(String(format: "bench-zoom: %@ first picture %.0f ms, detail ready %.0f ms, 100%% tiled %.0f ms (sharp %.0f ms), pan tiled %.0f ms (sharp %.0f ms), %d tiles, peak footprint %@",
                     url.lastPathComponent, (shown - t0) * 1000, (ready - t0) * 1000, (zoomed.done - z0) * 1000, (zoomed.sharp - z0) * 1000,
                     (panned.done - p0) * 1000, (panned.sharp - p0) * 1000, viewer.detail.tiles.count, MemoryFootprint.megabytes(peak)))
    }

    private func idle(_ url: URL) async {
        await viewer.waitForLoad()
        try? await Task.sleep(for: .seconds(1))
        let before = cpuSeconds()
        try? await Task.sleep(for: .seconds(10))
        let used = cpuSeconds() - before
        print(String(format: "bench-idle: %.2f%% CPU over 10 s", used / 10 * 100))
    }

    private func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }
}

/// Main-thread gaps over 50 ms (`--bench-tap`), seen by a 5 ms timer on the main run loop.
@MainActor
private final class StallMonitor {
    private(set) var stalls: [(at: CFTimeInterval, ms: Double)] = []
    private var last = CACurrentMediaTime()
    private var timer: Timer?

    func start() {
        last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 0.005, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if now - last > 0.05 { stalls.append((now, (now - last) * 1000)) }
        last = now
    }
}
