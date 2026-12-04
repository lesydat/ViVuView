import Foundation
/// Every adjustable constant of the app (thresholds, durations, sizes) lives here,
/// so tuning never means hunting through the code. See docs/TECH_SPEC.md.
/// User-facing options live in `Settings` (app target), not here.
public enum Tuning {
    /// Bundle identifier, also used as the logging/signpost subsystem.
    public static let bundleID = "app.vivuview.ViVuView"

    // MARK: Image tiers (docs/TECH_SPEC.md §4.1)

    /// Up to this size (and the GPU's texture limit) an image is one texture (tier S).
    public static let singleTextureMegapixels = 64.0
    /// A full-size decode (BGRA, level 0) may use at most physical memory / this (tier M; the pyramid's coarser
    /// levels add a third); beyond, subsample (tier L-B).
    public static let pyramidMemoryDivisor = 8.0
    /// Largest block (a tile, or a band of strips) the TIFF reader decodes per request; a file with bigger ones
    /// (typically the whole image in one strip) is not random access and goes to ImageIO.
    public static let regionBlockMaxMegapixels = 24.0
    /// Zooming past the stage-1 pixels by this factor asks for full resolution.
    public static let detailTrigger = 1.05
    /// Dwell time before a large image starts building its full-resolution pyramid.
    public static let detailDwell = 0.25

    /// GPU textures of thumbnails (tier 2): the budget grows with what the gallery and filmstrip show at once,
    /// so on-screen thumbnails never evict each other (a 5K gallery shows ~100 cells, ~1.6 MB each).
    public static let thumbnailTextureMinimumMB = 128
    /// Upper bound only against runaway use: a quarter of the Mac's memory.
    public static let thumbnailTextureMaximumMB = Int(ProcessInfo.processInfo.physicalMemory >> 20) / 4
    /// Corner radius of the main window, points, for pictures drawn outside it during an image change (they
    /// must match the window they hand over to). Measured: 17 on macOS 26+ with the compact toolbar, ~10 before.
    public static let windowCornerRadius: Double =
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 17 : 10
    /// Pictures larger than this make their thumbnail on the separate one-at-a-time lane (a 500 MP PNG takes ~4 s
    /// in ImageIO whatever the options).
    public static let thumbnailLargeMegapixels = 60.0
    /// Estimated bytes of one thumbnail texture (640 px long side, BGRA, mipmaps).
    public static let thumbnailTextureEstimate = 640 * 480 * 4 * 4 / 3
    /// Browsing must pause this long before the thumbnails around the current image are made: made while the
    /// user steps quickly they compete with the neighbours' screen decodes (docs/BENCH.md, M5).
    public static let navigationThumbnailDelay = 0.25

    // MARK: Gestures and animation (docs/UI_SPEC.md §4, §5)

    /// A swipe moves the picture this fraction of the screen width from start to end.
    public static let swipeTravelFraction = 0.35
    /// Released past this progress, a swipe changes the image.
    public static let swipeCommitFraction = 0.30
    /// …or released faster than this, points per millisecond.
    public static let swipeCommitVelocity = 1.2
    /// Points of finger travel before a swipe is decided horizontal or vertical.
    public static let swipeAxisLockDistance = 8.0
    /// End-of-folder bounce: duration, and how far it goes as a fraction of the view width.
    public static let bounceDuration = 0.22
    public static let bounceFraction = 0.04
    /// A full-screen request the system has not started within this many seconds is taken as refused (Esc
    /// pressed meanwhile waits for the transition, docs/UI_SPEC.md §6).
    public static let fullScreenRequestTimeout = 1.0
    /// File name under each gallery cell (docs/UI_SPEC.md §8): the space it adds below the picture (gap, 17pt line,
    /// room above the selection ring's bottom edge), points, and the column width below which names are left out
    /// (only a few letters would fit).
    public static let galleryCaptionHeight = 24.0
    public static let galleryCaptionMinColumnWidth = 140.0
    /// Corner radius of the gallery's pictures, points (the selection ring follows it, `SelectionRing.offset` further out).
    public static let galleryCornerRadius = 8.0
    /// Pinch in the gallery: this much magnification adds or removes one column.
    public static let galleryPinchStep = 0.2
    /// SVG zoomed in past one drawing of the whole document (docs/TECH_SPEC.md §4.5): tiles at screen resolution
    /// (`VectorTileGrid`). Virtual image = the renderer's page × 2^shift; the coarsest level spans this many output
    /// px along the long side (the fit drawing's size).
    public static let vectorMagnifyShift = 10
    public static let vectorBaseLongSide = 5120
    /// Tile side, output px. WebKit (6 MB diagram, 5K screen, the process at full priority): 1024 px tiles keep a
    /// 6000 pt/s drag sharp (longest blur 0–50 ms) and fill a fresh 100% view in ~0.2 s; 768 px and below fall behind
    /// (each tile has a fixed cost), 1536 px arrive in ~30 ms instead of ~18 ms, 2048 px leave 0.1 s gaps.
    /// CoreSVG parses the whole document for each tile, so bigger.
    public static let vectorTileSide = 1024
    public static let vectorTileSideCoreSVG = 2048
    /// Tiles being drawn at once (WebKit draws one page at a time; more queued would only go stale while panning;
    /// 3 measured no faster than 2).
    public static let vectorTilesInFlight = 2
    /// Look-ahead while panning: tiles where the view will be this long from now come right after the visible ones.
    /// Momentum slows with this time constant; no event for `vectorPanIdle` means the view stopped.
    public static let vectorTileLookahead = 0.25
    public static let vectorPanDecay = 0.3
    public static let vectorPanIdle = 0.1
    /// More visible tiles than this missing (a zoom or a long jump): tiles `vectorCoverLevels` levels coarser first.
    public static let vectorCoarseFirst = 8
    public static let vectorCoverLevels = 2
    /// A tile that has not come back after this long is given up (drawn again only after a reset).
    public static let vectorTileTimeout = 5.0
    /// SVGs drawn with WebKit (docs/TECH_SPEC.md §4.5): longest wait for one picture before giving up (CoreSVG then
    /// draws it; an 8192 px drawing of a 6 MB diagram took 18 s), and how long the web view is kept after the last
    /// picture.
    public static let svgWebKitTimeout = 60.0
    public static let svgWebKitIdleRelease = 30.0
    /// The page size (long side, CSS pixels) a WebKit-drawn SVG is laid out at once per load; every picture is then
    /// a snapshot of part of that page at some scale. Its own size within these bounds: below, a zoomed-in region
    /// would be a few page pixels blown up hundreds of times; above, the page gets needlessly big.
    public static let svgLayoutSide = 4096.0...16384.0
    /// Zoom between a gallery cell and the viewer.
    public static let galleryAnimation = 0.22
    /// Animated images keep this many decoded frames ahead of the one shown.
    public static let animationFramesAhead = 8
    /// The transition overlay stays this long after the main window shows again (two 60 Hz frames: both show
    /// the same picture, so nothing flashes).
    public static let transitionOverlayLinger = 0.034
    /// Hover chrome (title bar, status bar) and the auto-hide filmstrip go away after this long without the pointer.
    public static let chromeHideDelay = 2.0
    public static let filmstripHideDelay = 2.0
    /// The zoom badge stays this long.
    public static let zoomBadgeDuration = 1.0
    /// The spinner in the middle of the picture shows once a wait for pixels lasted this long (docs/UI_SPEC.md §11).
    public static let loadingSpinnerDelay = 0.3
    /// Launched to open a file (Finder): the window waits this long at most for the first picture before it shows
    /// empty with the spinner. Shown at once, the empty window flashed before every image (docs/UI_SPEC.md §11).
    public static let launchRevealTimeout = 1.0
    /// Dark halo around the bars' white text (alpha, blur radius in points), readable over light pictures too:
    /// the first value with the bars' darkness at 0%, the second at 80%, in between linearly. Two shadows are
    /// stacked (a tight one on each text or symbol view, a wider one over all of them), both with this alpha.
    public static let barTextShadowOpacityLight = 1.0
    public static let barTextShadowOpacityDark = 0.45
    public static let barTextShadowRadiusLight = 1.5
    public static let barTextShadowRadiusDark = 2.0
    public static let barTextShadowInnerRadius = 0.8
}
