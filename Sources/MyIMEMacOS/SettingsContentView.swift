@preconcurrency import AppKit

enum SettingsCategory: Int, CaseIterable {
    case translation
    case history
    case consents
    case bookmarks
    case dictionaries
    case candidateFilter
    case controls

    var title: String {
        switch self {
        case .translation: "翻訳"
        case .history: "履歴・学習"
        case .consents: "権限・同意"
        case .bookmarks: "ブックマーク"
        case .dictionaries: "辞書"
        case .candidateFilter: "候補フィルター"
        case .controls: "操作"
        }
    }

    var symbolName: String {
        switch self {
        case .translation: "globe"
        case .history: "clock.arrow.circlepath"
        case .consents: "hand.raised"
        case .bookmarks: "bookmark"
        case .dictionaries: "books.vertical"
        case .candidateFilter: "line.3.horizontal.decrease.circle"
        case .controls: "keyboard"
        }
    }
}

/// The categories on the left and the settings of the selected one on the
/// right. The settings scroll; the categories and the title stay
final class SettingsContentView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    /// What is kept when the settings are rebuilt
    struct DisplayState {
        let category: SettingsCategory
        let scrollOffsets: [SettingsCategory: CGFloat]
    }

    private static let sidebarWidth: CGFloat = 170
    private static let margin: CGFloat = 20

    private let categoryTable = NSTableView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let settingsScrollView = NSScrollView()
    private let documents: [SettingsCategory: NSView]
    private var displayedCategory: SettingsCategory?
    private var scrollOffsets: [SettingsCategory: CGFloat] = [:]

    /// Takes the focus when the window opens or its settings are rebuilt, so
    /// that a key press never lands on a button that removes something
    var initialFocusView: NSView { categoryTable }

    var displayState: DisplayState {
        var offsets = scrollOffsets
        let category = displayedCategory ?? .translation
        offsets[category] = settingsScrollView.contentView.bounds.minY
        return DisplayState(category: category, scrollOffsets: offsets)
    }

    init(frame: NSRect, groups: (SettingsCategory) -> [NSView]) {
        documents = Dictionary(
            uniqueKeysWithValues: SettingsCategory.allCases.map {
                ($0, Self.document(of: groups($0)))
            }
        )
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        layOut()
        select(.translation)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Called once the view has its final size, which limits the offset
    func restore(_ state: DisplayState) {
        select(state.category)
        scrollOffsets = state.scrollOffsets
        scrollToKeptOffset()
    }

    private func select(_ category: SettingsCategory) {
        categoryTable.selectRowIndexes(
            IndexSet(integer: category.rawValue),
            byExtendingSelection: false
        )
        display(category)
    }

    private func display(_ category: SettingsCategory) {
        guard category != displayedCategory, let document = documents[category] else {
            return
        }
        if let displayedCategory {
            scrollOffsets[displayedCategory] =
                settingsScrollView.contentView.bounds.minY
        }
        displayedCategory = category
        titleLabel.stringValue = category.title
        settingsScrollView.documentView = document
        let clipView = settingsScrollView.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clipView.topAnchor),
            document.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clipView.widthAnchor)
        ])
        scrollToKeptOffset()
    }

    private func scrollToKeptOffset() {
        guard let displayedCategory,
              let document = settingsScrollView.documentView else { return }
        layoutSubtreeIfNeeded()
        let clipView = settingsScrollView.contentView
        let maximum = max(document.frame.height - clipView.bounds.height, 0)
        let offset = scrollOffsets[displayedCategory] ?? 0
        clipView.scroll(to: NSPoint(x: 0, y: min(max(offset, 0), maximum)))
        settingsScrollView.reflectScrolledClipView(clipView)
    }

    // MARK: Layout

    private func layOut() {
        let column = NSTableColumn()
        column.width = Self.sidebarWidth - 40
        categoryTable.addTableColumn(column)
        categoryTable.headerView = nil
        categoryTable.style = .sourceList
        categoryTable.rowHeight = 28
        categoryTable.backgroundColor = .clear
        categoryTable.focusRingType = .none
        categoryTable.allowsEmptySelection = false
        categoryTable.allowsMultipleSelection = false
        categoryTable.setAccessibilityLabel("カテゴリ")
        categoryTable.dataSource = self
        categoryTable.delegate = self

        let categoryScrollView = NSScrollView()
        categoryScrollView.drawsBackground = false
        categoryScrollView.hasVerticalScroller = true
        categoryScrollView.autohidesScrollers = true
        categoryScrollView.horizontalScrollElasticity = .none
        categoryScrollView.documentView = categoryTable

        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow

        let divider = NSBox()
        divider.boxType = .separator

        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)

        settingsScrollView.drawsBackground = false
        settingsScrollView.hasVerticalScroller = true
        settingsScrollView.autohidesScrollers = true
        settingsScrollView.horizontalScrollElasticity = .none
        settingsScrollView.automaticallyAdjustsContentInsets = false

        sidebar.addSubview(categoryScrollView)
        for view in [sidebar, divider, titleLabel, settingsScrollView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        categoryScrollView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            categoryScrollView.topAnchor.constraint(
                equalTo: sidebar.topAnchor,
                constant: 8
            ),
            categoryScrollView.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            categoryScrollView.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            categoryScrollView.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),

            divider.topAnchor.constraint(equalTo: topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(
                equalTo: divider.trailingAnchor,
                constant: Self.margin
            ),
            titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: trailingAnchor,
                constant: -Self.margin
            ),

            settingsScrollView.topAnchor.constraint(
                equalTo: titleLabel.bottomAnchor,
                constant: 12
            ),
            settingsScrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            settingsScrollView.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            settingsScrollView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        layoutSubtreeIfNeeded()
        categoryTable.sizeLastColumnToFit()
    }

    private static func document(of groups: [NSView]) -> NSView {
        let stack = SettingsRows.fullWidthStack(groups, spacing: 20)
        let document = FlippedSettingsView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(
                equalTo: document.bottomAnchor,
                constant: -margin
            ),
            stack.leadingAnchor.constraint(
                equalTo: document.leadingAnchor,
                constant: margin
            ),
            stack.trailingAnchor.constraint(
                equalTo: document.trailingAnchor,
                constant: -margin
            )
        ])
        return document
    }

    // MARK: Categories

    func numberOfRows(in tableView: NSTableView) -> Int {
        SettingsCategory.allCases.count
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard let category = SettingsCategory(rawValue: row) else { return nil }
        let icon = NSImageView()
        icon.image = NSImage(
            systemSymbolName: category.symbolName,
            accessibilityDescription: nil
        )
        icon.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: category.title)
        label.lineBreakMode = .byTruncatingTail
        let cell = NSTableCellView()
        cell.imageView = icon
        cell.textField = label
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(
                lessThanOrEqualTo: cell.trailingAnchor
            ),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let category = SettingsCategory(rawValue: categoryTable.selectedRow) else {
            return
        }
        display(category)
    }
}

private final class FlippedSettingsView: NSView {
    override var isFlipped: Bool { true }
}

/// The rows of the settings, what is set on the left and its control on the
/// right, and the groups they are put in
enum SettingsRows {
    private static let rowHeight: CGFloat = 40
    private static let inset: CGFloat = 12

    static func group(title: String? = nil, rows: [NSView]) -> NSView {
        for row in rows.dropFirst() {
            addSeparator(to: row)
        }
        let background = NSBox()
        background.boxType = .custom
        background.titlePosition = .noTitle
        background.borderWidth = 0
        background.cornerRadius = 8
        if #available(macOS 14.0, *) {
            background.fillColor = .quaternarySystemFill
        } else {
            background.fillColor = .controlBackgroundColor
        }
        let stack = fullWidthStack(rows, spacing: 0)
        let group = NSView()
        for view in [background, stack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            group.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: group.topAnchor),
                view.bottomAnchor.constraint(equalTo: group.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: group.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: group.trailingAnchor)
            ])
        }
        guard let title else { return group }
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return fullWidthStack([label, group], spacing: 8)
    }

    static func row(_ title: String, control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.lineBreakMode = .byTruncatingMiddle
        label.allowsExpansionToolTips = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Below required, so that a control may be given its own width
        control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let row = NSView()
        for view in [label, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
            view.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: rowHeight),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: inset),
            control.leadingAnchor.constraint(
                greaterThanOrEqualTo: label.trailingAnchor,
                constant: inset
            ),
            control.trailingAnchor.constraint(
                equalTo: row.trailingAnchor,
                constant: -inset
            )
        ])
        return row
    }

    /// A vertical stack whose views all take its width
    static func fullWidthStack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private static func addSeparator(to row: NSView) {
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(separator)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: row.topAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            separator.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: inset),
            separator.trailingAnchor.constraint(
                equalTo: row.trailingAnchor,
                constant: -inset
            )
        ])
    }
}
