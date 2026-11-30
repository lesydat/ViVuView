import AppKit
import QuartzCore
import ViVuCore

/// A white arc that turns steadily while it grows and shrinks (it lengthens at the head, then the tail catches up),
/// with a dark halo like the overlays' text, so it shows over any picture with nothing behind it: the system
/// spinner is pale grey and hard to see over a light picture. Runs in Core Animation, no timer; standing still it is
/// an open ring.
@MainActor
final class Spinner: NSView {
    private static let turnPeriod: CFTimeInterval = 1.6
    private static let stretchPeriod: CFTimeInterval = 1.4
    private let halo = CALayer()
    private let arc = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Two shadows like the bars' text at 0% darkness: a tight one on the arc and a wider one around it, which
        // darkens the edge twice (one alone was too faint over white).
        for (shadowed, radius) in [(halo as CALayer, Tuning.barTextShadowRadiusLight), (arc, Tuning.barTextShadowInnerRadius)] {
            shadowed.shadowColor = NSColor.black.cgColor
            shadowed.shadowOpacity = Float(Tuning.barTextShadowOpacityLight)
            shadowed.shadowRadius = radius
            shadowed.shadowOffset = .zero
        }
        arc.fillColor = nil
        arc.strokeColor = NSColor(white: 1, alpha: 0.95).cgColor
        arc.lineCap = .round
        arc.strokeEnd = 0.75
        halo.addSublayer(arc)
        layer?.addSublayer(halo)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        let width = max(1.5, side * 0.1)
        // Sublayers of a view animate geometry changes by default: the arc would grow in on first show.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        halo.frame = bounds
        arc.frame = bounds
        arc.lineWidth = width
        // From the top, clockwise (y goes up here), the way it turns.
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: bounds.width / 2, y: bounds.height / 2), radius: (side - width) / 2 - 0.5,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        arc.path = path
    }

    func start() {
        guard arc.animation(forKey: "turn") == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = Self.turnPeriod
        turn.repeatCount = .infinity
        arc.add(turn, forKey: "turn")
        // First half the head runs ahead to almost a full ring, second half the tail catches up; the cycle ends where
        // it began (a dot at the top of the path), so it repeats without a jump.
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        let times: [NSNumber] = [0, 0.5, 1]
        let head = CAKeyframeAnimation(keyPath: "strokeEnd")
        head.values = [0.02, 1, 1]
        let tail = CAKeyframeAnimation(keyPath: "strokeStart")
        tail.values = [0, 0.28, 0.99]
        for part in [head, tail] {
            part.keyTimes = times
            part.timingFunctions = [ease, ease]
        }
        let stretch = CAAnimationGroup()
        stretch.animations = [head, tail]
        stretch.duration = Self.stretchPeriod
        stretch.repeatCount = .infinity
        arc.add(stretch, forKey: "stretch")
    }

    func stop() {
        arc.removeAllAnimations()
    }
}

/// The spinner in the middle of the picture while the user waits for pixels (docs/UI_SPEC.md §11): the arc alone, its
/// halo keeps it visible over any picture. It appears only once the wait lasted
/// `Tuning.loadingSpinnerDelay`, so quick decodes do not flash it.
@MainActor
final class LoadingSpinner: NSView {
    static let side: CGFloat = 40
    private let spinner = Spinner()
    private var showTask: Task<Void, Never>?
    private(set) var waiting = false
    /// On screen (scripts).
    private(set) var isShown = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Room around the arc for its halo.
        spinner.frame = CGRect(x: (Self.side - 22) / 2, y: (Self.side - 22) / 2, width: 22, height: 22)
        addSubview(spinner)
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
