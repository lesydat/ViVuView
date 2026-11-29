import AppKit
import ViVuCore

/// Filter by name in the viewer (docs/UI_SPEC.md §8): picked in the gallery, it limits ←/→, the filmstrip and the
/// position to the matching files until it is cleared (⇧⌘F, the chip in the title bar, the menus) or another file
/// or folder is opened.
extension ViewerController {
    /// `nav.all` filtered: the viewer browses `nav.entries`, and shows `url` from it.
    func applyFilter(_ filter: NameFilter, showing url: URL) {
        let previousURL = nav.currentURL
        let changed = filter != nav.filter
        nav.filter = filter
        nav.entries = filter.apply(nav.all)
        guard let target = nav.entries.firstIndex(where: { $0.url == url }) else {
            // Cannot happen (the gallery only opens matching files); never leave the viewer on a list without it.
            clearFilter()
            return
        }
        let previous = previousURL.flatMap { u in nav.entries.firstIndex { $0.url == u } }
        nav.index = target
        if changed { folderChanged() }
        if url != previousURL {
            nav.direction = target >= (previous ?? 0) ? 1 : -1
            currentChanged()
        } else {
            resizeWindowToImage()
            refreshPreload()
            updateStatus()
        }
        updateFilterChip()
    }

    /// Back to the whole folder, staying on the same image.
    func clearFilter() {
        guard nav.filter.isActive else { return }
        let url = nav.currentURL
        nav.filter = .none
        nav.entries = nav.all
        nav.index = url.flatMap { u in nav.entries.firstIndex { $0.url == u } } ?? nav.index.map { min($0, nav.entries.count - 1) }
        folderChanged()
        refreshPreload()
        updateStatus()
        updateFilterChip()
    }

    /// `/` or ⌘F: the gallery with the filter field ready, the current filter in it.
    func editFilter() {
        if !galleryOpen { openGallery() }
        guard galleryOpen else { return }
        showFilterField(true, focus: true)
    }

    func updateFilterChip() {
        titleBar.filter = nav.filter.isActive ? nav.filter.text : nil
    }

    /// ←/→ stopped at the first or last match: say why, and how to see the rest of the folder.
    func flashFilterEnd() {
        guard nav.filter.isActive else { return }
        zoomBadge.flash(String(localized: "viewer.filterEnd", defaultValue: "No more matches · ⇧⌘F shows the whole folder"))
    }
}
