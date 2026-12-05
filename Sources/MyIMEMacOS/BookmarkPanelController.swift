import AppKit
import MyIMECore

/// The ⌥B search's own panel: the bookmarks and history pages found, each
/// with the icon of its kind left of its title. It stays shown while the
/// search text is typed and converted
final class BookmarkPanelController {
    private let listPanel = CandidatePanelController()
    private static let spacing: CGFloat = 8

    var onListSelectionChanged: ((Int?) -> Void)? {
        get { listPanel.onSelectionChanged }
        set { listPanel.onSelectionChanged = newValue }
    }

    var isVisible: Bool { listPanel.isVisible }

    /// The panel, which the preview and other panels avoid
    var visibleFrame: NSRect? { listPanel.visibleFrame }

    /// `occupiedFrame` is what the conversion panels cover now; without it
    /// the list opens below the input position as the candidates do
    func showList(
        candidates: [String],
        icons: [CandidateRowIcon?] = [],
        caption: String? = nil,
        selectedIndex: Int?,
        reservesEmptyRow: Bool = false,
        near anchorFrame: NSRect,
        beside occupiedFrame: NSRect?
    ) {
        listPanel.show(
            candidates: candidates,
            rowIcons: icons,
            selectedIndex: selectedIndex,
            near: anchorFrame,
            caption: caption,
            reservesEmptyRow: reservesEmptyRow
        )
        if let occupiedFrame {
            listPanel.placeBeside(occupiedFrame, spacing: Self.spacing)
        }
    }

    func hide() {
        listPanel.onSelectionChanged = nil
        listPanel.hide()
    }
}
