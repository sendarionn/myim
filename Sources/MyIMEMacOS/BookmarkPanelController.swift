import AppKit
import MyIMECore

/// The two lists of the ⌥B search: the bookmarks found and the history
/// pages found, each in a panel of its own with the icon of its kind left
/// of the titles. Both stay shown while the search text is typed and
/// converted, and open and close together
final class BookmarkPanelController {
    struct Content {
        var rows: [String]
        var icons: [CandidateRowIcon?]
        var caption: String?
        var selectedIndex: Int?
        var reservesEmptyRow: Bool
        var onRowClick: (Int) -> Void
    }

    /// What the lists need, known before they are shown
    struct Size: Equatable {
        var widths: BrowserSearchLists<CGFloat>
        var captionHeight: CGFloat
    }

    private let panels = BrowserSearchLists(
        bookmarks: CandidatePanelController(),
        history: CandidatePanelController()
    )
    /// What the lists on screen need, kept for the conversion panels that
    /// leave room for them
    private(set) var size: Size?

    /// The list with its caption, which other panels avoid
    func visibleFrame(of list: BrowserSearchList) -> NSRect? {
        panels[list].visibleFrame
    }

    /// The rows of the list alone
    func rowsFrame(of list: BrowserSearchList) -> NSRect? {
        panels[list].isVisible ? panels[list].frame : nil
    }

    var visibleFrames: [NSRect] {
        BrowserSearchList.allCases.compactMap(visibleFrame(of:))
    }

    func measure(_ contents: BrowserSearchLists<Content>) -> Size {
        let sizes = BrowserSearchList.allCases.map {
            panels[$0].measure(
                candidates: contents[$0].rows,
                rowIcons: contents[$0].icons,
                caption: contents[$0].caption
            )
        }
        return Size(
            widths: BrowserSearchLists(bookmarks: sizes[0].width, history: sizes[1].width),
            captionHeight: sizes.map(\.captionHeight).max() ?? 0
        )
    }

    func show(
        _ contents: BrowserSearchLists<Content>,
        size: Size,
        at placements: BrowserSearchLists<CandidatePanelPlacement>,
        near inputFrame: NSRect
    ) {
        self.size = size
        // The list moving out of the other's way goes first
        let bookmarksEnd = placements.bookmarks.topLeft.x + placements.bookmarks.maximumWidth
        let historyGoesFirst = rowsFrame(of: .history).map { bookmarksEnd > $0.minX } ?? false
        for list in historyGoesFirst
            ? [BrowserSearchList.history, .bookmarks]
            : [.bookmarks, .history] {
            let content = contents[list]
            panels[list].show(
                candidates: content.rows,
                rowIcons: content.icons,
                selectedIndex: content.selectedIndex,
                near: inputFrame,
                caption: content.caption,
                reservesEmptyRow: content.reservesEmptyRow,
                placement: placements[list],
                // A message is a row too, but nothing to select
                onRowClick: { row in
                    content.onRowClick(row)
                    return true
                }
            )
        }
    }

    func hide() {
        size = nil
        BrowserSearchList.allCases.forEach { panels[$0].hide() }
    }
}
