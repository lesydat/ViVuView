import AppKit
import SwiftUI
import ViVuCore

/// Info panel state (docs/UI_SPEC.md §9).
@MainActor
final class InfoState {
    let model = InfoModel()
    var window: InfoPanelWindow?
    /// In full screen and in the gallery the panel overlays the right edge of the content instead.
    var overlay: NSView?
    var histogramURL: URL?
    var histogramTicket: DecodeTicket?
    /// The gallery hides the panel when it opens; I shows it over the grid until the gallery closes, without
    /// changing whether the viewer shows it (docs/UI_SPEC.md §9).
    var shownInGallery = false
}

extension ViewerController {
    /// The viewer shows the panel (the saved setting).
    var infoOpen: Bool { settings.infoPanelOpen }
    /// The panel is on screen now: in the gallery only once I asked for it there.
    var infoShown: Bool { galleryOpen ? infoPanelState.shownInGallery : infoOpen }

    func toggleInfo() {
        if galleryOpen {
            infoPanelState.shownInGallery.toggle()
        } else {
            // The window sized to the image makes room for the panel on its right, or takes the room back. Only a
            // window the screen held back is refitted to the new room; any other keeps its zoom: zoomed out, the
            // window shrinks to the picture and the viewport counts as fit, and refitting it threw the zoom away.
            let area = availableFrame.size
            let heldBack = window.frame.width >= area.width - 1 || window.frame.height >= area.height - 1
            settings.infoPanelOpen.toggle()
            if !isFullScreen && !fixedFrame && meta != nil {
                if heldBack && viewport.isFit {
                    if settings.openSize == .alwaysFit { fillScreenForFit() } else { resizeWindowToImage() }
                } else {
                    resizeWindowToImage(zoom: effectiveViewport.scale / unitScale)
                }
            }
        }
        layoutInfoPanel()
    }

    /// Shows, hides and places the panel for the current mode.
    func layoutInfoPanel() {
        let embedded = isFullScreen || galleryOpen
        guard infoShown, window.isVisible else {
            infoPanelState.window?.orderOut(nil)
            infoPanelState.overlay?.isHidden = true
            return
        }
        updateInfoModel()
        if embedded {
            infoPanelState.window?.orderOut(nil)
            if infoPanelState.overlay == nil {
                let hosting = NSHostingView(rootView: InfoPanelView(model: infoPanelState.model))
                let overlay = OverlayBackground.make(content: hosting)
                content.addSubview(overlay)
                infoPanelState.overlay = overlay
            }
            let b = content.bounds
            let top = galleryOpen ? galleryHeaderHeight : 0
            infoPanelState.overlay?.frame = CGRect(x: b.width - InfoPanelWindow.width, y: 0,
                                                   width: InfoPanelWindow.width, height: b.height - top)
            infoPanelState.overlay?.isHidden = false
        } else {
            infoPanelState.overlay?.isHidden = true
            let panel = infoPanelState.window ?? {
                let made = InfoPanelWindow(model: infoPanelState.model)
                infoPanelState.window = made
                return made
            }()
            if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
            panel.place(beside: window.frame, on: window.screen)
            panel.orderFront(nil)
        }
        requestHistogram()
    }

    /// Refreshes the panel's values (cheap; called with every status update).
    func updateInfoModel() {
        guard infoShown else { return }
        let model = infoPanelState.model
        model.info = info
        model.fileName = currentURL?.lastPathComponent ?? ""
        model.zoom = meta == nil ? "" : zoomText
        model.position = positionText ?? ""
        if let texture {
            let w = texture.texture.width, h = texture.texture.height
            model.shownResolution = texture.coverage >= 0.999 ? String(localized: "info.full", defaultValue: "full") + " (\(w)×\(h))" : "\(w)×\(h)"
        } else {
            model.shownResolution = ""
        }
        model.detail = detailInfoText
        if model.histogram != nil && infoPanelState.histogramURL != currentURL { model.histogram = nil }
        requestHistogram()
    }

    private var detailInfoText: String {
        switch detail.tier {
        case .region?: return String(localized: "info.detail.region", defaultValue: "read by region from the file, \(detail.tiles.count) tiles") + (detailStatus.map { ", \($0)" } ?? "")
        case .ramPyramid?: return detail.source == nil ? (detailStatus ?? "") : String(localized: "info.detail.ramPyramid", defaultValue: "RAM pyramid, \(detail.tiles.count) tiles")
        case .subsampled(let f)?: return String(localized: "info.detail.subsampled", defaultValue: "subsampled 1/\(f), \(detail.tiles.count) tiles")
        default: return detailStatus ?? ""
        }
    }

    /// Histogram from a small decode (or the RAM thumbnail), off the main thread.
    private func requestHistogram() {
        guard infoShown, let url = currentURL, infoPanelState.histogramURL != url else { return }
        infoPanelState.histogramURL = url
        infoPanelState.histogramTicket?.cancel()
        let store = thumbs.store
        infoPanelState.histogramTicket = scheduler.submit(.thumbnails, priority: .veryHigh, work: { _ in
            let pixels: PixelBuffer
            if let cached = store.get(url) {
                pixels = try ThumbnailStore.decode(cached)
            } else if let own = SourceFactory.ownThumbnail(url, longSide: 512) {
                pixels = own
            } else {
                pixels = try ImageIODecoder.thumbnail(url, maxPixel: 512)
            }
            return Histogram.compute(pixels)
        }, completion: { [weak self] result in
            guard let self, currentURL == url else { return }
            infoPanelState.model.histogram = try? result.get()
        })
    }
}
