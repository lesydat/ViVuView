import Foundation

/// Zoom rules shared by keys, wheel and pinch.
public enum ZoomSteps {
    /// Largest zoom, relative to 100%.
    public static let maxRelative = 32.0
    /// Levels a key step never jumps over, relative to 100% (docs/UI_SPEC.md §6), besides fit.
    public static let stopsRelative = [0.5, 1, 2]

    /// `fitScale` is the fit the fit key gives, not the one of a window that has followed the zoom (a window at its
    /// minimum size would pull the floor down step after step).
    public static func limits(fitScale: Double, unitScale: Double) -> ClosedRange<Double> {
        let low = min(fitScale, unitScale) / 4
        return low...(unitScale * maxRelative)
    }

    /// How close counts as "there": a third of a step, at most 5% (docs/UI_SPEC.md §6). As a ratio above 1.
    public static func snapRatio(factor: Double) -> Double {
        min(pow(factor, 1.0 / 3), 1.05)
    }

    /// One key step in or out. Fit, 50%, 100%, 200% and the floor and ceiling are stops: a step that would cross one,
    /// or land close to it (51% next to 50%), lands on it. A stop close to where the step starts counts as reached,
    /// and 50%, 100% or 200% close to fit give way to fit, so no step is a tiny one.
    /// `otherUnitScale`: 100% of the other render unit (Pixel while in Point mode and back), a stop too; 50%, 100% or
    /// 200% close to it give way to it.
    public static func step(from scale: Double, factor: Double, zoomIn: Bool, fitScale: Double, unitScale: Double,
                            otherUnitScale: Double? = nil) -> Double {
        let range = limits(fitScale: fitScale, unitScale: unitScale)
        let target = min(max(zoomIn ? scale * factor : scale / factor, range.lowerBound), range.upperBound)
        let snap = snapRatio(factor: factor)
        func close(_ a: Double, _ b: Double) -> Bool { max(a, b) / min(a, b) <= snap }
        let other = otherUnitScale.flatMap { close($0, fitScale) || !range.contains($0) ? nil : $0 }
        let marks = stopsRelative.map { $0 * unitScale }.filter { mark in
            !close(mark, fitScale) && !(other.map { close(mark, $0) } ?? false)
        }
        let stops = ([range.lowerBound, fitScale, range.upperBound] + marks + (other.map { [$0] } ?? [])).sorted()
        for stop in zoomIn ? stops : stops.reversed() {
            let ahead = zoomIn ? stop > scale : stop < scale
            guard ahead, !close(stop, scale) else { continue }
            let reached = zoomIn ? stop <= target * snap : stop >= target / snap
            return reached ? stop : target
        }
        return target
    }
}
