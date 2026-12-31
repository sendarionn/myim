@preconcurrency import AppKit
import MyIMECore
import OSLog

enum CandidateNavigationDirection: Equatable {
    case left
    case right
    case up
    case down
}

private final class CandidateCollectionView: NSCollectionView {
    var onRowClick: ((Int) -> Void)?
    var onRowDoubleClick: ((Int) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// What a click selects or commits is up to the owner, so the rows are
    /// never highlighted by themselves. The second press of a double click
    /// is not one more click: another list may already be in its place
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let row = indexPathForItem(at: point)?.item else { return }
        switch event.clickCount {
        case 1: onRowClick?(row)
        case 2: onRowDoubleClick?(row)
        default: break
        }
    }
}

enum PanelShortcutGuideStyle {
    static let font = NSFont.systemFont(ofSize: 11)
    static let color = NSColor.secondaryLabelColor
    static let horizontalPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 4

    static var isEnabled: Bool { false }
}

enum CandidatePanelItemStyle {
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    static let minimumWidth: CGFloat = 32
    static let maximumWidth: CGFloat = 240
    static let maximumPanelWidth: CGFloat = 360
    static let spacing: CGFloat = 2
    static let maximumVisibleCount = 4
    static let horizontalPadding: CGFloat = 9
    static let verticalPadding: CGFloat = 9
    static let accessorySpacing: CGFloat = 8
    static let accessoryFont = NSFont.systemFont(ofSize: 8)
    /// The icon left of a page's title in the ⌥B search, one width for
    /// both kinds so the titles line up
    static let rowIconWidth: CGFloat = 14
    static let rowIconSpacing: CGFloat = 6
    static func rowIconImage(_ icon: CandidateRowIcon) -> NSImage? {
        NSImage(
            systemSymbolName: icon.symbolName,
            accessibilityDescription: icon.accessibilityDescription
        )?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
    }
    static let inputCaretWidth: CGFloat = 1
    static let inputCaretHeight: CGFloat = 16
    static let height = ceil(
        font.ascender - font.descender + font.leading
    ) + verticalPadding * 2

    /// Of `count` rows with the spacing between them; the filter panel
    /// beside the candidates is laid out on the same rows
    static func height(ofRows count: Int) -> CGFloat {
        CGFloat(count) * height + CGFloat(max(count - 1, 0)) * spacing
    }
}

final class CandidateInlineCaretView: NSView {
    private static let caretSpacing: CGFloat = 1
    private var text = ""
    private var textColor = NSColor.labelColor
    private var isCaretVisible = true
    private var caretTimer: DispatchSourceTimer?

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let textSize = Self.textSize(for: text)
        return NSSize(
            width: ceil(
                textSize.width
                    + Self.caretSpacing
                    + CandidatePanelItemStyle.inputCaretWidth
            ),
            height: max(
                ceil(textSize.height),
                CandidatePanelItemStyle.inputCaretHeight
            )
        )
    }

    deinit {
        caretTimer?.cancel()
    }

    static func requiredWidth(for text: String) -> CGFloat {
        ceil(
            textSize(for: text).width
                + caretSpacing
                + CandidatePanelItemStyle.inputCaretWidth
        )
    }

    func configure(text: String, color: NSColor, isActive: Bool) {
        if self.text != text {
            self.text = text
            invalidateIntrinsicContentSize()
        }
        textColor = color
        updateCaretTimer(isActive: isActive)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let attributes = Self.textAttributes(color: textColor)
        let textSize = (text as NSString).size(withAttributes: attributes)
        let textOrigin = NSPoint(
            x: 0,
            y: max((bounds.height - textSize.height) / 2, 0)
        )
        (text as NSString).draw(at: textOrigin, withAttributes: attributes)

        guard isCaretVisible else { return }
        let caretRect = NSRect(
            x: textSize.width + Self.caretSpacing,
            y: max(
                (bounds.height - CandidatePanelItemStyle.inputCaretHeight) / 2,
                0
            ),
            width: CandidatePanelItemStyle.inputCaretWidth,
            height: CandidatePanelItemStyle.inputCaretHeight
        )
        textColor.setFill()
        caretRect.fill()
    }

    private static func textSize(for text: String) -> NSSize {
        (text as NSString).size(
            withAttributes: textAttributes(color: .labelColor)
        )
    }

    private static func textAttributes(color: NSColor)
        -> [NSAttributedString.Key: Any] {
        [
            .font: CandidatePanelItemStyle.font,
            .foregroundColor: color
        ]
    }

    private func updateCaretTimer(isActive: Bool) {
        guard isActive else {
            caretTimer?.cancel()
            caretTimer = nil
            isCaretVisible = true
            return
        }
        guard caretTimer == nil else { return }
        isCaretVisible = true
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + .milliseconds(500),
            repeating: .milliseconds(500),
            leeway: .milliseconds(50)
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.isCaretVisible.toggle()
            self.needsDisplay = true
        }
        caretTimer = timer
        timer.resume()
    }
}

final class CandidatePanelRowView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let inlineCaretView = CandidateInlineCaretView()
    private let inputCaretTrailingSpacer = NSView()
    private let accessoryLabel = NSTextField(labelWithString: "●")
    private let iconView = NSImageView()
    private let contentStack = NSStackView()
    private var text = ""
    private var accessory = CandidateAccessory.none
    private var icon: CandidateRowIcon?
    private var showsInputCaret = false
    private var fixedWidthConstraint: NSLayoutConstraint?
    private var fixedHeightConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = CandidatePanelItemStyle.font
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        inlineCaretView.translatesAutoresizingMaskIntoConstraints = false
        inlineCaretView.setContentHuggingPriority(.required, for: .horizontal)
        inlineCaretView.setContentCompressionResistancePriority(
            .required,
            for: .horizontal
        )
        inputCaretTrailingSpacer.translatesAutoresizingMaskIntoConstraints = false
        inputCaretTrailingSpacer.setContentHuggingPriority(
            .defaultLow,
            for: .horizontal
        )
        inputCaretTrailingSpacer.setContentCompressionResistancePriority(
            .defaultLow,
            for: .horizontal
        )
        accessoryLabel.font = CandidatePanelItemStyle.accessoryFont
        accessoryLabel.alignment = .center
        accessoryLabel.setContentHuggingPriority(.required, for: .horizontal)
        accessoryLabel.setContentCompressionResistancePriority(
            .required,
            for: .horizontal
        )
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.distribution = .fill
        contentStack.spacing = CandidatePanelItemStyle.accessorySpacing
        contentStack.detachesHiddenViews = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleNone
        iconView.imageAlignment = .alignCenter
        iconView.widthAnchor.constraint(
            equalToConstant: CandidatePanelItemStyle.rowIconWidth
        ).isActive = true
        iconView.isHidden = true
        contentStack.addArrangedSubview(iconView)
        contentStack.setCustomSpacing(CandidatePanelItemStyle.rowIconSpacing, after: iconView)
        contentStack.addArrangedSubview(label)
        contentStack.addArrangedSubview(inlineCaretView)
        contentStack.addArrangedSubview(inputCaretTrailingSpacer)
        contentStack.addArrangedSubview(accessoryLabel)
        addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: CandidatePanelItemStyle.horizontalPadding
            ),
            contentStack.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: -CandidatePanelItemStyle.horizontalPadding
            ),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// For a row outside a collection view, which takes the clicks of its
    /// own rows
    var onClick: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The panel is never the key window, so every click is a first one
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let onClick else {
            super.mouseDown(with: event)
            return
        }
        // The second press of a double click is not one more click
        if event.clickCount == 1 { onClick() }
    }

    func configure(
        text: String,
        isSelected: Bool,
        accessory: CandidateAccessory = .none,
        icon: CandidateRowIcon? = nil,
        showsInputCaret: Bool = false
    ) {
        self.text = text
        self.accessory = accessory
        if icon != self.icon || iconView.image == nil, let icon {
            iconView.image = CandidatePanelItemStyle.rowIconImage(icon)
        }
        self.icon = icon
        iconView.isHidden = icon == nil
        self.showsInputCaret = showsInputCaret
        label.stringValue = text
        label.isHidden = showsInputCaret
        inlineCaretView.isHidden = !showsInputCaret
        contentStack.setCustomSpacing(0, after: inlineCaretView)
        inputCaretTrailingSpacer.isHidden = !showsInputCaret
        accessoryLabel.isHidden = accessory != .alternateCommit
        layer?.backgroundColor = isSelected
            ? NSColor.controlAccentColor.cgColor
            : NSColor.clear.cgColor
        label.textColor = isSelected
            ? .alternateSelectedControlTextColor
            : .labelColor
        inlineCaretView.configure(
            text: text,
            color: isSelected
                ? .alternateSelectedControlTextColor
                : .labelColor,
            isActive: showsInputCaret
        )
        accessoryLabel.textColor = isSelected
            ? .alternateSelectedControlTextColor
            : .secondaryLabelColor
        // Light on the selected row's accent, as the title is
        iconView.contentTintColor = isSelected
            ? .alternateSelectedControlTextColor
            : .secondaryLabelColor
    }

    func updateSelection(_ isSelected: Bool) {
        configure(
            text: text,
            isSelected: isSelected,
            accessory: accessory,
            icon: icon,
            showsInputCaret: showsInputCaret
        )
    }

    func setFixedSize(width: CGFloat, height: CGFloat) {
        if fixedWidthConstraint == nil {
            fixedWidthConstraint = widthAnchor.constraint(equalToConstant: width)
            fixedHeightConstraint = heightAnchor.constraint(equalToConstant: height)
            fixedWidthConstraint?.isActive = true
            fixedHeightConstraint?.isActive = true
        } else {
            fixedWidthConstraint?.constant = width
            fixedHeightConstraint?.constant = height
        }
    }
}

private final class CandidateCollectionItem: NSCollectionViewItem {
    private let rowView = CandidatePanelRowView(frame: .zero)

    override func loadView() {
        view = rowView
        updateSelectionAppearance()
    }

    override var isSelected: Bool {
        didSet {
            updateSelectionAppearance()
        }
    }

    func configure(
        text: String,
        accessory: CandidateAccessory,
        icon: CandidateRowIcon?,
        showsInputCaret: Bool
    ) {
        rowView.configure(
            text: text,
            isSelected: isSelected,
            accessory: accessory,
            icon: icon,
            showsInputCaret: showsInputCaret
        )
    }

    private func updateSelectionAppearance() {
        guard isViewLoaded else {
            return
        }

        rowView.updateSelection(isSelected)
    }
}

/// Panels to be placed right of a candidate panel, which it leaves room
/// for before they are shown
struct CandidatePanelNeighbors {
    /// With the space before them
    var width: CGFloat
    /// What their caption adds to the height of the row
    var captionHeight: CGFloat
}

final class CandidatePanelController: NSObject {
    private static let itemIdentifier = NSUserInterfaceItemIdentifier(
        "candidateItem"
    )
    private static let itemHeight = CandidatePanelItemStyle.height
    private static let maximumRows = 4
    private static let anchorSpacing: CGFloat = 8
    private static let guideSpacing: CGFloat = 4
    private static let minimumGuideWidth: CGFloat = 180
    private static let maximumGuideWidth: CGFloat = 300

    private let panel: PassiveInputPanel
    private let guidePanel: NSPanel
    private let collectionView: CandidateCollectionView
    private let layout: NSCollectionViewFlowLayout
    private let scrollView: CandidatePageScrollView
    private let guideLabel: NSTextView
    private var candidates: [String] = []
    private var accessories: [CandidateAccessory] = []
    private var rowIcons: [CandidateRowIcon?] = []
    private var inputCaretIndicators: [Bool] = []
    private var itemSizes: [NSSize] = []

    /// Takes the mouse also while the calendar's formats are chosen, whose
    /// keys another panel takes in a modal session
    var takesMouseWhenModal: Bool {
        get { panel.worksWhenModal }
        set { panel.worksWhenModal = newValue }
    }

    /// Diagnostics of the panel appearing and disappearing, enabled with
    /// `defaults write io.github.sendarionn.inputmethod.myime PanelDiagnosticsEnabled -bool true`;
    /// they record where it was shown or hidden from, never the text
    private static let diagnosticsKey = "PanelDiagnosticsEnabled"
    private static let diagnosticsLogger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "candidate-panel"
    )
    private let panelID = String(UInt(bitPattern: ObjectIdentifier(NSObject()).hashValue) % 100_000)

    private var isDiagnosing: Bool {
        UserDefaults.standard.bool(forKey: Self.diagnosticsKey)
    }

    private func notePanelChange(_ change: String, file: StaticString, line: UInt) {
        guard isDiagnosing else { return }
        Self.diagnosticsLogger.notice(
            "PANELDIAG \(change, privacy: .public) panel=\(self.panelID, privacy: .public) at=\(String(describing: file), privacy: .public):\(line, privacy: .public) rows=\(self.candidates.count, privacy: .public) frame=\(NSStringFromRect(self.panel.frame), privacy: .public)"
        )
    }

    override init() {
        collectionView = CandidateCollectionView()
        layout = NSCollectionViewFlowLayout()
        scrollView = CandidatePageScrollView()
        guideLabel = NSTextView(frame: .zero)
        panel = PassiveInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        guidePanel = PassiveInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: 180, height: 24),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )

        super.init()

        panel.applyInputPanelStyle()
        guidePanel.applyInputPanelStyle()
        panel.becomesKeyOnlyIfNeeded = true
        guidePanel.becomesKeyOnlyIfNeeded = true
        layout.minimumInteritemSpacing = CandidatePanelItemStyle.spacing
        layout.minimumLineSpacing = CandidatePanelItemStyle.spacing
        layout.scrollDirection = .vertical
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            CandidateCollectionItem.self,
            forItemWithIdentifier: Self.itemIdentifier
        )

        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScroller = nil
        scrollView.horizontalScroller = nil
        scrollView.drawsBackground = false

        guideLabel.font = PanelShortcutGuideStyle.font
        guideLabel.textColor = PanelShortcutGuideStyle.color
        guideLabel.isEditable = false
        guideLabel.isSelectable = false
        guideLabel.drawsBackground = false
        guideLabel.textContainerInset = .zero
        guideLabel.textContainer?.lineFragmentPadding = 0
        guideLabel.textContainer?.widthTracksTextView = true
        guideLabel.isHorizontallyResizable = false
        guideLabel.isVerticallyResizable = true
        guideLabel.isHidden = true

        let contentView = NSView()
        contentView.wantsLayer = true
        contentView.addSubview(scrollView)
        panel.contentView = contentView

        let guideContentView = NSView()
        guideContentView.addSubview(guideLabel)
        guidePanel.contentView = guideContentView
    }

    var frame: NSRect {
        panel.frame
    }

    var isVisible: Bool {
        isPanelShown
    }

    var auxiliaryFrames: [NSRect] {
        isGuideShown ? [guidePanel.frame] : []
    }

    var visibleFrame: NSRect? {
        guard isPanelShown else { return nil }
        return isGuideShown
            ? panel.frame.union(guidePanel.frame)
            : panel.frame
    }

    func rowFrame(at index: Int) -> NSRect? {
        guard candidates.indices.contains(index) else { return nil }
        collectionView.layoutSubtreeIfNeeded()
        guard let item = collectionView.item(
            at: IndexPath(item: index, section: 0)
        ) else { return nil }
        let windowFrame = item.view.convert(item.view.bounds, to: nil)
        return panel.convertToScreen(windowFrame)
    }

    /// 右隣のパネルが画面内へ収まるよう、候補パネル一式を左へ移動する
    func makeRoomOnRight(width: CGFloat, spacing: CGFloat) {
        guard isPanelShown,
              let visibleFrame = screenContaining(panel.frame)?.visibleFrame else {
            return
        }
        let groupFrame = isGuideShown
            ? panel.frame.union(guidePanel.frame)
            : panel.frame
        let requestedShift = min(
            visibleFrame.maxX - width - spacing - panel.frame.maxX,
            0
        )
        let availableShift = visibleFrame.minX - groupFrame.minX
        let shift = max(requestedShift, availableShift)
        guard shift < 0 else { return }
        panel.setFrameOrigin(NSPoint(
            x: panel.frame.minX + shift,
            y: panel.frame.minY
        ))
        if isGuideShown {
            guidePanel.setFrameOrigin(NSPoint(
                x: guidePanel.frame.minX + shift,
                y: guidePanel.frame.minY
            ))
        }
    }

    func contains(screenPoint: NSPoint) -> Bool {
        (isPanelShown && panel.frame.contains(screenPoint))
            || (isGuideShown && guidePanel.frame.contains(screenPoint))
    }

    /// Beside `anchorFrame` with the tops aligned, on the right when this
    /// panel and `trailingWidth` more after it fit there and on the left
    /// otherwise, so a panel opening after this one does not push it over
    /// the anchor
    func placeBeside(
        _ anchorFrame: NSRect,
        keepingRoomOnRight trailingWidth: CGFloat,
        spacing: CGFloat = 8
    ) {
        let visibleFrame = screenContaining(anchorFrame)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let width = panel.frame.width
        let right = anchorFrame.maxX + spacing
        let x = right + width + trailingWidth <= visibleFrame.maxX
            ? right
            : max(anchorFrame.minX - spacing - width - trailingWidth, visibleFrame.minX)
        let y = min(
            max(anchorFrame.maxY - panel.frame.height, visibleFrame.minY),
            visibleFrame.maxY - panel.frame.height
        )
        let deltaX = x - panel.frame.minX
        let deltaY = y - panel.frame.minY
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        if isGuideShown {
            guidePanel.setFrameOrigin(NSPoint(
                x: guidePanel.frame.minX + deltaX,
                y: guidePanel.frame.minY + deltaY
            ))
        }
    }

    func placeBeside(_ anchorFrame: NSRect, spacing: CGFloat = 8) {
        let visibleFrame = screenContaining(anchorFrame)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let origin = CandidateFilterPanelPlacement.origin(
            beside: CandidateFilterPanelRect(
                x: anchorFrame.minX,
                y: anchorFrame.minY,
                width: anchorFrame.width,
                height: anchorFrame.height
            ),
            panelWidth: panel.frame.width,
            panelHeight: panel.frame.height,
            visibleFrame: CandidateFilterPanelRect(
                x: visibleFrame.minX,
                y: visibleFrame.minY,
                width: visibleFrame.width,
                height: visibleFrame.height
            ),
            spacing: spacing
        )
        let panelOrigin = NSPoint(x: origin.x, y: origin.y)
        let deltaX = panelOrigin.x - panel.frame.minX
        let deltaY = panelOrigin.y - panel.frame.minY
        panel.setFrameOrigin(panelOrigin)
        if isGuideShown {
            guidePanel.setFrameOrigin(NSPoint(
                x: guidePanel.frame.minX + deltaX,
                y: guidePanel.frame.minY + deltaY
            ))
        }
    }

    func placeLeft(
        of anchorFrame: NSRect,
        spacing: CGFloat = 8
    ) {
        placeOutside(anchorFrame, onLeft: true, spacing: spacing)
    }

    func placeRight(
        of anchorFrame: NSRect,
        spacing: CGFloat = 8
    ) {
        placeOutside(anchorFrame, onLeft: false, spacing: spacing)
    }

    private func placeOutside(
        _ anchorFrame: NSRect,
        onLeft: Bool,
        spacing: CGFloat
    ) {
        let visibleFrame = screenContaining(anchorFrame)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let x = onLeft
            ? anchorFrame.minX - spacing - panel.frame.width
            : anchorFrame.maxX + spacing
        let y = min(
            max(anchorFrame.maxY - panel.frame.height, visibleFrame.minY),
            visibleFrame.maxY - panel.frame.height
        )
        let deltaX = x - panel.frame.minX
        let deltaY = y - panel.frame.minY
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        // A caption stays attached to its panel
        guard isGuideShown else { return }
        guidePanel.setFrameOrigin(NSPoint(
            x: guidePanel.frame.minX + deltaX,
            y: guidePanel.frame.minY + deltaY
        ))
    }

    func offsetHorizontally(by offset: CGFloat) {
        guard offset != 0 else { return }
        panel.setFrameOrigin(NSPoint(
            x: panel.frame.minX + offset,
            y: panel.frame.minY
        ))
        if isGuideShown {
            guidePanel.setFrameOrigin(NSPoint(
                x: guidePanel.frame.minX + offset,
                y: guidePanel.frame.minY
            ))
        }
    }

    /// Without a handler, a click or a scroll on the rows does nothing
    func show(
        candidates: [String],
        alternateCommitIndicators: [Bool] = [],
        rowIcons: [CandidateRowIcon?] = [],
        inputCaretIndicators: [Bool] = [],
        selectedIndex: Int?,
        near anchorFrame: NSRect,
        guide: String? = nil,
        caption: String? = nil,
        isAccented: Bool = false,
        reservedRightWidth: CGFloat = 0,
        reservesEmptyRow: Bool = false,
        alignsToReservedTop: Bool = false,
        minimumPanelText: String? = nil,
        neighbors: CandidatePanelNeighbors? = nil,
        placement: CandidatePanelPlacement? = nil,
        onRowClick: ((Int) -> Void)? = nil,
        onRowDoubleClick: ((Int) -> Void)? = nil,
        onPageScroll: ((Int) -> Void)? = nil,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        let wasHidden = !isPanelShown
        let wasOnScreen = panel.isVisible
        let frameBefore = panel.frame
        let cancelledHide = isHidePending
        // Shown again for the same key, the panel is not taken off screen
        isHidePending = false
        collectionView.onRowClick = onRowClick
        collectionView.onRowDoubleClick = onRowDoubleClick
        scrollView.onPageScroll = onPageScroll
        panel.contentView?.layer?.borderWidth = isAccented ? 2 : 0
        panel.contentView?.layer?.borderColor = isAccented
            ? NSColor.controlAccentColor.cgColor
            : NSColor.clear.cgColor
        let previousRows = (
            self.candidates, self.accessories, self.inputCaretIndicators, self.rowIcons
        )
        self.candidates = candidates
        // What each candidate is decides its mark, never its text
        self.accessories = candidates.indices.map {
            CandidateAccessory.resolve(
                hasDistinctCommitText: alternateCommitIndicators.indices.contains($0)
                    && alternateCommitIndicators[$0]
            )
        }
        self.rowIcons = candidates.indices.map {
            rowIcons.indices.contains($0) ? rowIcons[$0] : nil
        }
        self.inputCaretIndicators = candidates.indices.map {
            inputCaretIndicators.indices.contains($0)
                ? inputCaretIndicators[$0]
                : false
        }
        let measuredItemSizes = candidates.indices.map {
            itemSize(
                for: candidates[$0],
                accessory: self.accessories[$0],
                icon: self.rowIcons[$0],
                showsInputCaret: self.inputCaretIndicators[$0]
            )
        }

        let screen = NSScreen.inputScreen(containing: anchorFrame)
        let visibleFrame = screen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)

        // A caption names the panel itself, so it is shown even while
        // shortcut guides are disabled
        let guideText = (caption ?? guide)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasGuide = (caption != nil || PanelShortcutGuideStyle.isEnabled)
            && !guideText.isEmpty
        guideLabel.isHidden = !hasGuide
        let maximumPanelWidth = min(
            CandidatePanelItemStyle.maximumPanelWidth,
            visibleFrame.width,
            placement?.maximumWidth ?? .greatestFiniteMagnitude
        )
        let measuredGuideWidth = hasGuide ? Self.guideTextWidth(guideText) : 0
        let shortcutGuideWidth = hasGuide
            ? min(
                max(
                    measuredGuideWidth
                        + PanelShortcutGuideStyle.horizontalPadding * 2,
                    Self.minimumGuideWidth
                ),
                min(Self.maximumGuideWidth, maximumPanelWidth)
            )
            : 0
        let contentWidth = min(
            max(
                measuredItemSizes.map(\.width).max()
                    ?? CandidatePanelItemStyle.minimumWidth,
                minimumPanelText.map {
                    itemSize(
                        for: $0,
                        accessory: .none,
                        icon: nil,
                        showsInputCaret: false
                    ).width
                }
                    ?? CandidatePanelItemStyle.minimumWidth
            ),
            maximumPanelWidth
        )
        let panelWidth: CGFloat
        let guideWidth: CGFloat
        if caption != nil, hasGuide {
            let width = CaptionedPanelWidth.resolve(
                contentWidth: contentWidth,
                captionWidth: measuredGuideWidth
                    + PanelShortcutGuideStyle.horizontalPadding * 2,
                maximumWidth: maximumPanelWidth
            )
            panelWidth = width.panel
            guideWidth = width.caption
        } else {
            panelWidth = contentWidth
            guideWidth = shortcutGuideWidth
        }
        let previousItemSizes = itemSizes
        itemSizes = candidates.map { _ in
            NSSize(width: panelWidth, height: Self.itemHeight)
        }
        let visibleItemCount = candidates.isEmpty && reservesEmptyRow
            ? 1
            : min(candidates.count, Self.maximumRows)
        let panelHeight = CandidatePanelItemStyle.height(
            ofRows: visibleItemCount
        )
        let reservedPanelHeight = CandidatePanelItemStyle.height(
            ofRows: Self.maximumRows
        )
        let guideTextHeight = layOutGuide(guideText, width: guideWidth)
        let guideHeight = hasGuide ? guideTextHeight : 0
        let panelSize = NSSize(
            width: panelWidth,
            height: panelHeight
        )
        scrollView.frame = NSRect(
            x: 0,
            y: 0,
            width: panelWidth,
            height: panelHeight
        )
        let guideSize = NSSize(width: guideWidth, height: guideHeight)
        guideLabel.frame = NSRect(
            x: PanelShortcutGuideStyle.horizontalPadding,
            y: PanelShortcutGuideStyle.verticalPadding,
            width: max(
                guideWidth - PanelShortcutGuideStyle.horizontalPadding * 2,
                0
            ),
            height: max(
                guideHeight - PanelShortcutGuideStyle.verticalPadding * 2,
                0
            )
        )
        panel.contentView?.wantsLayer = isAccented
        panel.contentView?.layer?.borderWidth = isAccented
            ? 2
            : 0
        panel.contentView?.layer?.borderColor = isAccented
            ? NSColor.controlAccentColor.cgColor
            : NSColor.clear.cgColor
        // A panel on screen changes all at once: the rows are loaded and
        // laid out before it is resized or moved, and nothing in between is
        // drawn, so it never shows empty or with the rows of before
        if panel.isVisible {
            panel.disableScreenUpdatesUntilFlush()
            guidePanel.disableScreenUpdatesUntilFlush()
        }
        // Rows shown as they are are not loaded again, so moving the
        // selection or a result that changes nothing does not redraw them
        let rowsChanged = previousRows.0 != self.candidates
            || previousRows.1 != self.accessories
            || previousRows.2 != self.inputCaretIndicators
            || previousRows.3 != self.rowIcons
        let reloads = rowsChanged || previousItemSizes != itemSizes || !panel.isVisible
        if reloads {
            collectionView.reloadData()
            collectionView.layoutSubtreeIfNeeded()
        }
        if let selectedIndex {
            if collectionView.selectionIndexPaths != [IndexPath(item: selectedIndex, section: 0)] {
                select(index: selectedIndex)
            }
        } else if !collectionView.selectionIndexPaths.isEmpty {
            clearSelection()
        }

        if let placement {
            place(panelSize, guideSize: hasGuide ? guideSize : nil, at: placement)
        } else {
            positionPanels(
                near: anchorFrame,
                visibleFrame: visibleFrame,
                hasGuide: hasGuide,
                panelSize: panelSize,
                guideSize: guideSize,
                reservedPanelHeight: reservedPanelHeight,
                reservedRightWidth: reservedRightWidth,
                neighbors: neighbors,
                alignsToReservedTop: alignsToReservedTop
            )
        }
        // Brought to the front only when not already in front
        let ordersFront = !panel.isVisible || !panel.occlusionState.contains(.visible)
        Self.orderFrontIfNeeded(panel)
        if wasHidden {
            notePanelChange("show", file: file, line: line)
        }
        if isDiagnosing {
            let laidOutNow = collectionView.visibleItems().count
            let detail = "update reload=\(reloads) rowsChanged=\(rowsChanged) frameChanged=\(frameBefore != panel.frame) orderFront=\(ordersFront) wasOnScreen=\(wasOnScreen) cancelledHide=\(cancelledHide) selected=\(selectedIndex.map(String.init) ?? "none") window=\(panel.windowNumber) occlusionVisible=\(panel.occlusionState.contains(.visible)) itemsNow=\(laidOutNow)"
            notePanelChange(detail, file: file, line: line)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.notePanelChange(
                    "nextRunLoop items=\(self.collectionView.visibleItems().count) onScreen=\(self.panel.isVisible)",
                    file: file,
                    line: line
                )
            }
        }
        if hasGuide {
            Self.orderFrontIfNeeded(guidePanel)
        } else {
            guidePanel.orderOut(nil)
        }
    }

    /// The width the rows and their caption take, and the height the
    /// caption adds with the space before it, before any of it is shown
    func measure(
        candidates: [String],
        rowIcons: [CandidateRowIcon?],
        caption: String?
    ) -> (width: CGFloat, captionHeight: CGFloat) {
        let contentWidth = candidates.indices.map {
            itemSize(
                for: candidates[$0],
                accessory: .none,
                icon: rowIcons.indices.contains($0) ? rowIcons[$0] : nil,
                showsInputCaret: false
            ).width
        }.max() ?? CandidatePanelItemStyle.minimumWidth
        let caption = caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !caption.isEmpty else { return (contentWidth, 0) }
        let width = CaptionedPanelWidth.resolve(
            contentWidth: contentWidth,
            captionWidth: Self.guideTextWidth(caption)
                + PanelShortcutGuideStyle.horizontalPadding * 2,
            maximumWidth: CandidatePanelItemStyle.maximumPanelWidth
        )
        return (
            width.panel,
            Self.guideSpacing + layOutGuide(caption, width: width.caption)
        )
    }

    private static func guideTextWidth(_ text: String) -> CGFloat {
        text.components(separatedBy: .newlines)
            .map {
                ceil(($0 as NSString).size(
                    withAttributes: [.font: PanelShortcutGuideStyle.font]
                ).width)
            }
            .max() ?? 0
    }

    /// Lays the guide's text out in a panel of the width, and returns the
    /// height the panel needs for it
    private func layOutGuide(_ text: String, width: CGFloat) -> CGFloat {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byCharWrapping
        guideLabel.textStorage?.setAttributedString(NSAttributedString(
            string: text,
            attributes: [
                .font: PanelShortcutGuideStyle.font,
                .foregroundColor: PanelShortcutGuideStyle.color,
                .paragraphStyle: paragraphStyle
            ]
        ))
        let contentWidth = max(
            width - PanelShortcutGuideStyle.horizontalPadding * 2,
            1
        )
        guideLabel.frame = NSRect(x: 0, y: 0, width: contentWidth, height: 10_000)
        guideLabel.textContainer?.containerSize = NSSize(
            width: contentWidth,
            height: CGFloat.greatestFiniteMagnitude
        )
        guard !text.isEmpty,
              let textContainer = guideLabel.textContainer,
              let layoutManager = guideLabel.layoutManager else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height)
            + 2 + PanelShortcutGuideStyle.verticalPadding * 2
    }

    private static func orderFrontIfNeeded(_ panel: NSPanel) {
        guard !panel.isVisible || !panel.occlusionState.contains(.visible) else { return }
        panel.orderFrontRegardless()
    }

    func select(index: Int) {
        guard candidates.indices.contains(index) else {
            return
        }

        let indexPath = IndexPath(item: index, section: 0)
        collectionView.selectionIndexPaths = [indexPath]
        collectionView.scrollToItems(
            at: [indexPath],
            scrollPosition: [.nearestHorizontalEdge, .nearestVerticalEdge]
        )
    }

    func adjacentIndex(
        from index: Int,
        direction: CandidateNavigationDirection
    ) -> Int? {
        guard candidates.indices.contains(index) else {
            return nil
        }

        collectionView.layoutSubtreeIfNeeded()
        let currentPath = IndexPath(item: index, section: 0)
        guard let currentFrame = layout.layoutAttributesForItem(
            at: currentPath
        )?.frame else {
            return nil
        }

        let currentCenter = NSPoint(
            x: currentFrame.midX,
            y: currentFrame.midY
        )
        let rowTolerance = Self.itemHeight / 2
        var best: (index: Int, primary: CGFloat, secondary: CGFloat)?

        for candidateIndex in candidates.indices where candidateIndex != index {
            let path = IndexPath(item: candidateIndex, section: 0)
            guard let frame = layout.layoutAttributesForItem(at: path)?.frame else {
                continue
            }

            let deltaX = frame.midX - currentCenter.x
            let deltaY = frame.midY - currentCenter.y
            let isFlipped = collectionView.isFlipped
            let score: (CGFloat, CGFloat)?

            switch direction {
            case .left where deltaX < 0 && abs(deltaY) < rowTolerance:
                score = (abs(deltaX), abs(deltaY))
            case .right where deltaX > 0 && abs(deltaY) < rowTolerance:
                score = (abs(deltaX), abs(deltaY))
            case .up where (isFlipped ? deltaY < 0 : deltaY > 0):
                score = (abs(deltaY), abs(deltaX))
            case .down where (isFlipped ? deltaY > 0 : deltaY < 0):
                score = (abs(deltaY), abs(deltaX))
            default:
                score = nil
            }

            guard let score else {
                continue
            }
            if best == nil
                || score.0 < best!.primary
                || (score.0 == best!.primary && score.1 < best!.secondary) {
                best = (candidateIndex, score.0, score.1)
            }
        }

        return best?.index
    }

    func clearSelection() {
        collectionView.selectionIndexPaths = []
    }

    /// Closed as far as the input method can tell at once; on screen it
    /// stays until the key being handled is done, so a panel shown again
    /// for the same key, as when a commit offers next inputs or a typed
    /// letter replaces them, never blinks out
    func hide(file: StaticString = #fileID, line: UInt = #line) {
        if isPanelShown {
            notePanelChange("hide", file: file, line: line)
        }
        guard panel.isVisible || guidePanel.isVisible else { return }
        guard !isHidePending else { return }
        isHidePending = true
        let requested = Date()
        // The panels go off the screen also when their owner released the
        // controller in the meantime
        DispatchQueue.main.async { [weak self, panel, guidePanel] in
            guard let self else {
                panel.orderOut(nil)
                guidePanel.orderOut(nil)
                return
            }
            guard self.isHidePending else { return }
            self.isHidePending = false
            self.notePanelChange(
                "offscreen afterMs=\(Int(Date().timeIntervalSince(requested) * 1000))",
                file: file,
                line: line
            )
            self.panel.orderOut(nil)
            self.guidePanel.orderOut(nil)
        }
    }

    /// Takes the panel off the screen at once, for a modal session opened
    /// from inside the main queue's work, where the deferred hide cannot
    /// run until the session ends
    func hideImmediately(file: StaticString = #fileID, line: UInt = #line) {
        hide(file: file, line: line)
        guard isHidePending else { return }
        isHidePending = false
        panel.orderOut(nil)
        guidePanel.orderOut(nil)
    }

    /// A hide waiting for the end of the key being handled
    private var isHidePending = false

    private var isPanelShown: Bool { panel.isVisible && !isHidePending }
    private var isGuideShown: Bool { guidePanel.isVisible && !isHidePending }

    private func itemSize(
        for candidate: String,
        accessory: CandidateAccessory,
        icon: CandidateRowIcon?,
        showsInputCaret: Bool
    ) -> NSSize {
        let textWidth = showsInputCaret
            ? CandidateInlineCaretView.requiredWidth(for: candidate)
            : labelWidth(
                text: candidate,
                font: CandidatePanelItemStyle.font
            )
        let accessoryWidth: CGFloat = switch accessory {
        case .none:
            0
        case .alternateCommit:
            labelWidth(
                text: "●",
                font: CandidatePanelItemStyle.accessoryFont
            ) + CandidatePanelItemStyle.accessorySpacing
        }
        let iconWidth = icon == nil
            ? 0
            : CandidatePanelItemStyle.rowIconWidth + CandidatePanelItemStyle.rowIconSpacing
        return NSSize(
            width: CandidateRowWidth.resolve(
                textWidth: textWidth,
                accessoryWidth: accessoryWidth + iconWidth,
                horizontalPadding: CandidatePanelItemStyle.horizontalPadding,
                minimumWidth: CandidatePanelItemStyle.minimumWidth,
                maximumTextWidth: CandidatePanelItemStyle.maximumWidth,
                maximumPanelWidth: CandidatePanelItemStyle.maximumPanelWidth
            ),
            height: Self.itemHeight
        )
    }

    private func labelWidth(text: String, font: NSFont) -> CGFloat {
        let field = NSTextField(labelWithString: text)
        field.font = font
        return ceil(field.fittingSize.width)
    }

    private func positionPanels(
        near anchorFrame: NSRect,
        visibleFrame: NSRect,
        hasGuide: Bool,
        panelSize: NSSize,
        guideSize: NSSize,
        reservedPanelHeight: CGFloat,
        reservedRightWidth: CGFloat,
        neighbors: CandidatePanelNeighbors?,
        alignsToReservedTop: Bool
    ) {
        let guideExtent = max(
            hasGuide ? Self.guideSpacing + guideSize.height : 0,
            neighbors?.captionHeight ?? 0
        )
        // Room is left for panels of another group only where all of them
        // fit; otherwise they go in a row of their own
        let reservedWidth = max(reservedRightWidth, 0)
        let trailingWidth = neighbors.map {
            panelSize.width + reservedWidth + $0.width <= visibleFrame.width
                ? $0.width : 0
        } ?? 0
        let groupHeight = panelSize.height + guideExtent
        let reservedGroupHeight = reservedPanelHeight + guideExtent
        let fitsBelow = anchorFrame.minY - Self.anchorSpacing
            - reservedGroupHeight
            >= visibleFrame.minY
        // Above the input, fewer rows leave the space under them to a
        // full-height panel beside this one, whose top is aligned
        let raisedHeight = alignsToReservedTop
            ? reservedPanelHeight - panelSize.height
            : 0
        let panelY = fitsBelow
            ? anchorFrame.minY - Self.anchorSpacing - panelSize.height
            : anchorFrame.maxY + Self.anchorSpacing + raisedHeight
        let maximumPanelX = max(
            visibleFrame.minX,
            visibleFrame.maxX - panelSize.width - reservedWidth - trailingWidth
        )
        let panelX = min(
            max(anchorFrame.minX, visibleFrame.minX),
            maximumPanelX
        )
        let panelOrigin = NSPoint(
            x: panelX,
            y: min(max(panelY, visibleFrame.minY), visibleFrame.maxY - groupHeight)
        )
        let panelFrame = NSRect(origin: panelOrigin, size: panelSize)
        if panel.frame != panelFrame {
            panel.setFrame(panelFrame, display: false)
        }
        guard hasGuide else { return }
        let guideX = min(
            max(panelOrigin.x, visibleFrame.minX),
            visibleFrame.maxX - guideSize.width
        )
        let guideY = fitsBelow
            ? panelOrigin.y - Self.guideSpacing - guideSize.height
            : panelOrigin.y + panelSize.height + Self.guideSpacing
        let guideFrame = NSRect(origin: NSPoint(x: guideX, y: guideY), size: guideSize)
        if guidePanel.frame != guideFrame {
            guidePanel.setFrame(guideFrame, display: false)
        }
    }

    private func place(
        _ size: NSSize,
        guideSize: NSSize?,
        at placement: CandidatePanelPlacement
    ) {
        let panelFrame = NSRect(
            x: placement.topLeft.x,
            y: placement.topLeft.y - size.height,
            width: size.width,
            height: size.height
        )
        if panel.frame != panelFrame {
            panel.setFrame(panelFrame, display: false)
        }
        guard let guideSize else { return }
        let guideFrame = NSRect(
            x: panelFrame.minX,
            y: placement.isCaptionBelow
                ? panelFrame.minY - Self.guideSpacing - guideSize.height
                : panelFrame.maxY + Self.guideSpacing,
            width: guideSize.width,
            height: guideSize.height
        )
        if guidePanel.frame != guideFrame {
            guidePanel.setFrame(guideFrame, display: false)
        }
    }

    private func screenContaining(_ frame: NSRect) -> NSScreen? {
        NSScreen.inputScreen(containing: frame)
    }
}

extension CandidatePanelController: NSCollectionViewDataSource {
    func collectionView(
        _ collectionView: NSCollectionView,
        numberOfItemsInSection section: Int
    ) -> Int {
        candidates.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(
            withIdentifier: Self.itemIdentifier,
            for: indexPath
        )
        guard let candidateItem = item as? CandidateCollectionItem else {
            return item
        }

        candidateItem.configure(
            text: candidates[indexPath.item],
            accessory: accessories[indexPath.item],
            icon: rowIcons[indexPath.item],
            showsInputCaret: inputCaretIndicators[indexPath.item]
        )
        return candidateItem
    }
}

extension CandidatePanelController: NSCollectionViewDelegateFlowLayout {
    func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
        guard itemSizes.indices.contains(indexPath.item) else {
            return NSSize(
                width: CandidatePanelItemStyle.minimumWidth,
                height: Self.itemHeight
            )
        }

        return itemSizes[indexPath.item]
    }
}
