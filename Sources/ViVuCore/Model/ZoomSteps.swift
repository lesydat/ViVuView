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

    /// One key step in or out. Crossing fit, 50%, 100% or 200% stops there first, so each is always reachable.
    public static func step(from scale: Double, factor: Double, zoomIn: Bool, fitScale: Double, unitScale: Double) -> Double {
        let target = zoomIn ? scale * factor : scale / factor
        let stops = ([fitScale] + stopsRelative.map { $0 * unitScale }).sorted()
        for stop in zoomIn ? stops : stops.reversed() {
            let crosses = zoomIn ? (scale < stop * 0.999 && target > stop * 1.001) : (scale > stop * 1.001 && target < stop * 0.999)
            if crosses { return stop }
        }
        let range = limits(fitScale: fitScale, unitScale: unitScale)
        return min(max(target, range.lowerBound), range.upperBound)
    }
}
