import AppKit
import QuartzCore
import ViVuCore

/// Spokes fading around a circle, turning a spoke at a time like the system spinner, but white like the overlays'
/// text: the system one is pale grey and hard to see over a light picture. Runs in Core Animation, no timer; standing
/// still it still looks like a spinner.
@MainActor
final class Spinner: NSView {
    private static let spokes = 8
    private static let period: CFTimeInterval = 0.8
    private let replicator = CAReplicatorLayer()
    private let spoke = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Each next spoke counter-clockwise (y-up) and fainter: the trail behind the brightest as it turns clockwise.
        replicator.instanceCount = Self.spokes
        replicator.instanceTransform = CATransform3DMakeRotation(2 * .pi / CGFloat(Self.spokes), 0, 0, 1)
        replicator.instanceAlphaOffset = -0.75 / Float(Self.spokes)
        spoke.backgroundColor = NSColor(white: 1, alpha: 0.95).cgColor
        replicator.addSublayer(spoke)
        layer?.addSublayer(replicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        let width = max(1.5, side / 8), length = side * 0.3
        // Sublayers of a view animate geometry changes by default: the spokes would grow in on first show.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        replicator.frame = bounds
        spoke.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY + side / 2 - length, width: width, height: length)
        spoke.cornerRadius = width / 2
    }

    func start() {
        guard replicator.animation(forKey: "turn") == nil else { return }
        let n = Self.spokes
        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        turn.values = (0..<n).map { -2 * Double.pi * Double($0) / Double(n) }
        turn.keyTimes = (0...n).map { NSNumber(value: Double($0) / Double(n)) }
        turn.calculationMode = .discrete
        turn.duration = Self.period
        turn.repeatCount = .infinity
        replicator.add(turn, forKey: "turn")
    }

    func stop() {
        replicator.removeAnimation(forKey: "turn")
    }
}

/// The spinner in the middle of the picture while the user waits for pixels (docs/UI_SPEC.md §11): on a small glass
/// tile like the zoom badge, so it shows over any picture. It appears only once the wait lasted
/// `Tuning.loadingSpinnerDelay`, so quick decodes do not flash it.
@MainActor
final class LoadingSpinner: NSView {
    static let side: CGFloat = 44
    private let spinner = Spinner()
    private var showTask: Task<Void, Never>?
    private(set) var waiting = false
    /// On screen (scripts).
    private(set) var isShown = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let holder = TextShadowHolder()
        spinner.frame = CGRect(x: (Self.side - 22) / 2, y: (Self.side - 22) / 2, width: 22, height: 22)
        holder.addSubview(spinner)
        let background = OverlayBackground.make(content: holder, cornerRadius: 12)
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(String(localized: "status.loading", defaultValue: "loading…"))
        alphaValue = 0
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `restart`: another image is now current, its wait starts from zero (holding an arrow key through pictures still
    /// loading shows nothing).
    func update(waiting: Bool, restart: Bool = false) {
        if restart, self.waiting {
            self.waiting = false
            showTask?.cancel()
            showTask = nil
            show(false)
        }
        guard waiting != self.waiting else { return }
        self.waiting = waiting
        showTask?.cancel()
        showTask = nil
        guard waiting else { show(false); return }
        showTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Tuning.loadingSpinnerDelay))
            guard let self, !Task.isCancelled, self.waiting else { return }
            self.show(true)
        }
    }

    private func show(_ on: Bool) {
        guard on != isShown else { return }
        isShown = on
        if on { spinner.start() }
        setVisible(self, on)
        if !on {
            // Stopped once faded out, unless shown again meanwhile.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !self.isShown else { return }
                self.spinner.stop()
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
