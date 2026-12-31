import AppKit
import MyIMECore

/// The two lists of the ⌥B search: the bookmarks found and the history
/// pages found, each in a panel of its own with the icon of its kind left
/// of the titles. A list the search found nothing in has no panel until it
/// has pages again; the search goes on without it
final class BookmarkPanelController {
    struct Content {
        var rows: [String]
        var icons: [CandidateRowIcon?]
        var caption: String?
        var selectedIndex: Int?
        var reservesEmptyRow: Bool
        var onRowClick: (Int) -> Void
        var onRowDoubleClick: (Int) -> Void
        var onPageScroll: (Int) -> Void
    }

    struct Contents {
        /// nil for a list that is not shown
        var lists: BrowserSearchLists<Content?>
        /// The search text by itself, for a search on selected text with no
        /// list to have it as its caption
        var searchText: String?
    }

    /// What the lists need, known before they are shown
    struct Size: Equatable {
        /// Of the panels shown, from the left
        var widths: [CGFloat]
        var rowsHeight: CGFloat
        var captionHeight: CGFloat
    }

    private let panels = BrowserSearchLists(
        bookmarks: CandidatePanelController(),
        history: CandidatePanelController()
    )
    private lazy var searchTextPanel = BookmarkSearchTextPanel()
    private var isSearchTextShown = false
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
            + (isSearchTextShown ? [searchTextPanel.frame] : [])
    }

    func measure(_ contents: Contents) -> Size {
        if let searchText = contents.searchText {
            let size = searchTextPanel.measure(searchText)
            return Size(widths: [size.width], rowsHeight: size.height, captionHeight: 0)
        }
        let sizes = BrowserSearchList.allCases.compactMap { list in
            contents.lists[list].map {
                panels[list].measure(
                    candidates: $0.rows,
                    rowIcons: $0.icons,
                    caption: $0.caption
                )
            }
        }
        return Size(
            widths: sizes.map(\.width),
            rowsHeight: CandidatePanelItemStyle.height(
                ofRows: CandidatePanelItemStyle.maximumVisibleCount
            ),
            captionHeight: sizes.map(\.captionHeight).max() ?? 0
        )
    }

    /// `placements` has one for each panel shown, from the left
    func show(
        _ contents: Contents,
        size: Size,
        at placements: [CandidatePanelPlacement],
        near inputFrame: NSRect
    ) {
        self.size = size
        if let searchText = contents.searchText, let placement = placements.first {
            searchTextPanel.show(searchText, at: placement)
            isSearchTextShown = true
            return
        }
        let shown = BrowserSearchList.allCases.compactMap { list in
            contents.lists[list].map { (list: list, content: $0) }
        }
        var steps = Array(zip(shown, placements))
        // The list moving out of the other's way goes first
        if steps.count == 2, let historyFrame = rowsFrame(of: .history),
           steps[0].1.topLeft.x + steps[0].1.maximumWidth > historyFrame.minX {
            steps.reverse()
        }
        for ((list, content), placement) in steps {
            panels[list].show(
                candidates: content.rows,
                rowIcons: content.icons,
                selectedIndex: content.selectedIndex,
                near: inputFrame,
                caption: content.caption,
                reservesEmptyRow: content.reservesEmptyRow,
                placement: placement,
                onRowClick: content.onRowClick,
                onRowDoubleClick: content.onRowDoubleClick,
                onPageScroll: content.onPageScroll
            )
        }
    }

    /// Takes the panels with nothing to show any more off the screen at
    /// once, before others move to where they are
    func hidePanels(notIn contents: Contents) {
        for list in BrowserSearchList.allCases where contents.lists[list] == nil {
            panels[list].clearSelection()
            panels[list].hideImmediately()
        }
        if contents.searchText == nil { hideSearchText() }
    }

    func hide() {
        size = nil
        BrowserSearchList.allCases.forEach { panels[$0].hide() }
        hideSearchText()
    }

    private func hideSearchText() {
        guard isSearchTextShown else { return }
        isSearchTextShown = false
        searchTextPanel.hide()
    }
}

/// The search text alone, looking as it does as the caption of a list
private final class BookmarkSearchTextPanel {
    private static let maximumWidth: CGFloat = 300
    private let label = NSTextField(wrappingLabelWithString: "")
    private let panel = PassiveInputPanel(
        contentRect: NSRect(x: 0, y: 0, width: 180, height: 24),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
    )

    init() {
        panel.applyInputPanelStyle()
        panel.becomesKeyOnlyIfNeeded = true
        label.font = PanelShortcutGuideStyle.font
        label.textColor = PanelShortcutGuideStyle.color
        label.isSelectable = false
        label.lineBreakMode = .byCharWrapping
        let contentView = NSView()
        contentView.addSubview(label)
        panel.contentView = contentView
    }

    var frame: NSRect { panel.frame }

    func measure(_ text: String, maximumWidth: CGFloat = maximumWidth) -> NSSize {
        label.stringValue = text
        let horizontal = PanelShortcutGuideStyle.horizontalPadding * 2
        let size = label.cell?.cellSize(forBounds: NSRect(
            x: 0,
            y: 0,
            width: max(maximumWidth - horizontal, 1),
            height: 10_000
        )) ?? .zero
        return NSSize(
            width: min(ceil(size.width) + horizontal, maximumWidth),
            height: ceil(size.height) + PanelShortcutGuideStyle.verticalPadding * 2
        )
    }

    func show(_ text: String, at placement: CandidatePanelPlacement) {
        let size = measure(text, maximumWidth: placement.maximumWidth)
        panel.setFrame(
            NSRect(
                x: placement.topLeft.x,
                y: placement.topLeft.y - size.height,
                width: size.width,
                height: size.height
            ),
            display: false
        )
        label.frame = NSRect(origin: .zero, size: size).insetBy(
            dx: PanelShortcutGuideStyle.horizontalPadding,
            dy: PanelShortcutGuideStyle.verticalPadding
        )
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}
