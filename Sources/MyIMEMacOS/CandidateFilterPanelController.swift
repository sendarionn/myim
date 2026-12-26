@preconcurrency import AppKit
import MyIMECore

private enum CandidateFilterPanelStyle {
    static let font = CandidatePanelItemStyle.font
    static let horizontalPanelPadding: CGFloat = 6
    static let itemSpacing = CandidatePanelItemStyle.spacing
    static let labelSpacing: CGFloat = 4
    static let textPadding: CGFloat = 6
    /// Kept around each item for the frame shown while the keys go to it
    static let focusInset: CGFloat = 3
    /// Of an empty field, for its caret and for clicking
    static let minimumFieldWidth = CandidatePanelItemStyle.minimumWidth
    static let maximumPanelWidth = CandidatePanelItemStyle.maximumPanelWidth
    /// The rows are those of the candidates, so both line up side by side
    static let itemHeight = CandidatePanelItemStyle.height

    static func drawItem(in bounds: NSRect, isSelected: Bool, isFocused: Bool) {
        let body = bounds.insetBy(dx: focusInset, dy: focusInset)
        (isSelected ? NSColor.controlAccentColor : .controlBackgroundColor).setFill()
        body.fill()
        if !isSelected {
            NSColor.separatorColor.setFill()
            body.frame(withWidth: 1)
        }
        if isFocused {
            NSColor.controlAccentColor.setFill()
            bounds.frame(withWidth: 2)
        }
    }

    static func textWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// Shows the text typed for a condition. The panel never becomes key, so the
/// text and its caret are drawn from what the input method holds
private final class CandidateFilterFieldView: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private let measuringLabel = NSTextField(labelWithString: "")
    private let caretView = CandidateInlineCaretView()
    private let clipView = NSView()
    private var isFocused = false

    init(accessibilityLabel: String) {
        super.init(frame: .zero)
        label.font = CandidateFilterPanelStyle.font
        label.lineBreakMode = .byTruncatingHead
        measuringLabel.font = CandidateFilterPanelStyle.font
        clipView.clipsToBounds = true
        clipView.addSubview(label)
        clipView.addSubview(caretView)
        addSubview(clipView)
        setAccessibilityElement(true)
        setAccessibilityRole(.textField)
        setAccessibilityLabel(accessibilityLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        CandidateFilterPanelStyle.drawItem(
            in: bounds,
            isSelected: false,
            isFocused: isFocused
        )
    }

    /// Fits all of `text` with the caret as well as without it, so the width
    /// stays when the keys go to another item
    func width(for text: String) -> CGFloat {
        typealias Style = CandidateFilterPanelStyle
        measuringLabel.stringValue = text
        let textWidth = max(
            CandidateInlineCaretView.requiredWidth(for: text),
            ceil(measuringLabel.fittingSize.width)
        )
        return max(
            textWidth + (Style.focusInset + Style.textPadding) * 2,
            Style.minimumFieldWidth
        )
    }

    func configure(text: String, isFocused: Bool) {
        self.isFocused = isFocused
        label.stringValue = text
        label.isHidden = isFocused
        caretView.isHidden = !isFocused
        caretView.configure(text: text, color: .labelColor, isActive: isFocused)
        setAccessibilityValue(text)

        let inset = CandidateFilterPanelStyle.focusInset
        clipView.frame = bounds.insetBy(
            dx: inset + CandidateFilterPanelStyle.textPadding,
            dy: inset
        )
        let labelHeight = ceil(label.fittingSize.height)
        label.frame = NSRect(
            x: 0,
            y: (clipView.bounds.height - labelHeight) / 2,
            width: clipView.bounds.width,
            height: labelHeight
        )
        // The end being typed stays in sight in text longer than the field
        let caretWidth = CandidateInlineCaretView.requiredWidth(for: text)
        caretView.frame = NSRect(
            x: min(clipView.bounds.width - caretWidth, 0),
            y: 0,
            width: caretWidth,
            height: clipView.bounds.height
        )
        needsDisplay = true
    }
}

private final class CandidateFilterTypeButton: NSButton {
    private var isFocused = false

    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        font = CandidateFilterPanelStyle.font
        setButtonType(.pushOnPushOff)
        isBordered = false
        refusesFirstResponder = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let isSelected = state == .on
        CandidateFilterPanelStyle.drawItem(
            in: bounds,
            isSelected: isSelected,
            isFocused: isFocused
        )
        let text = title as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: CandidateFilterPanelStyle.font,
            .foregroundColor: isSelected
                ? NSColor.alternateSelectedControlTextColor
                : NSColor.labelColor
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: NSPoint(
                x: (bounds.width - size.width) / 2,
                y: (bounds.height - size.height) / 2
            ),
            withAttributes: attributes
        )
    }

    func configure(isSelected: Bool, isFocused: Bool) {
        self.isFocused = isFocused
        state = isSelected ? .on : .off
        needsDisplay = true
    }
}

private final class CandidateFilterContentView: NSView {
    override var isFlipped: Bool { true }
}

/// The fixed conditions of the candidate filter beside the candidates
final class CandidateFilterPanelController: NSObject {
    struct Content: Equatable {
        var characterCountText = ""
        var containsText = ""
        var selectedCharacterTypes: Set<CandidateFilterItem> = []
        /// nil while the keys go to the candidates
        var focusedItem: CandidateFilterItem?
    }

    static let spacing: CGFloat = 8

    var onItemClick: ((CandidateFilterItem) -> Void)?

    private let panel: NSPanel
    private let contentView = CandidateFilterContentView()
    private let characterCountField = CandidateFilterFieldView(
        accessibilityLabel: "文字数"
    )
    private let containsField = CandidateFilterFieldView(
        accessibilityLabel: "含む文字列"
    )
    private let fieldRows: [(field: CandidateFilterFieldView, label: NSTextField)]
    private static let typeColumnCount = 2
    /// Row by row
    private let typeButtons: [(item: CandidateFilterItem, button: CandidateFilterTypeButton)] = [
        (.hiragana, CandidateFilterTypeButton(title: "ひらがな")),
        (.katakana, CandidateFilterTypeButton(title: "カタカナ")),
        (.kanji, CandidateFilterTypeButton(title: "漢字")),
        (.alphanumeric, CandidateFilterTypeButton(title: "英数字"))
    ]
    /// The same for all the buttons, from the longest title
    private let typeButtonWidth: CGFloat

    override init() {
        fieldRows = [
            (characterCountField, "文字"),
            (containsField, "を含む")
        ].map { field, title in
            let label = NSTextField(labelWithString: title)
            label.font = CandidateFilterPanelStyle.font
            let size = label.fittingSize
            label.setFrameSize(NSSize(
                width: ceil(size.width),
                height: size.height
            ))
            return (field, label)
        }
        let longestTitleWidth = typeButtons.map {
            CandidateFilterPanelStyle.textWidth($0.button.title)
        }.max() ?? 0
        typeButtonWidth = longestTitleWidth
            + (CandidateFilterPanelStyle.textPadding
                + CandidateFilterPanelStyle.focusInset) * 2
        panel = PassiveInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()
        contentView.wantsLayer = true
        panel.contentView = contentView
        panel.applyInputPanelStyle()
        panel.becomesKeyOnlyIfNeeded = true
        addItems()
        panel.setContentSize(layoutItems(for: Content()))

        characterCountField.onClick = { [weak self] in
            self?.onItemClick?(.characterCount)
        }
        containsField.onClick = { [weak self] in
            self?.onItemClick?(.contains)
        }
        for (_, button) in typeButtons {
            button.target = self
            button.action = #selector(typeButtonClicked(_:))
        }
        configure(Content())
    }

    var frame: NSRect { panel.frame }
    var isVisible: Bool { panel.isVisible }
    var visibleFrame: NSRect? { panel.isVisible ? panel.frame : nil }

    @objc private func typeButtonClicked(_ sender: NSButton) {
        guard let item = typeButtons.first(where: { $0.button === sender })?.item
        else { return }
        onItemClick?(item)
    }

    private func addItems() {
        for row in fieldRows {
            contentView.addSubview(row.field)
            contentView.addSubview(row.label)
        }
        for (_, button) in typeButtons {
            contentView.addSubview(button)
        }
    }

    /// The width of the panel for `content`: the wider of the fields with
    /// their labels and the buttons
    func width(for content: Content) -> CGFloat {
        typealias Style = CandidateFilterPanelStyle
        let rowWidths = zip(fieldRows, fieldWidths(for: content)).map {
            $1 + Style.labelSpacing + $0.label.frame.width
        }
        let buttonsWidth = typeButtonWidth * CGFloat(Self.typeColumnCount)
            + Style.itemSpacing * CGFloat(Self.typeColumnCount - 1)
        return ceil(
            max(rowWidths.max() ?? 0, buttonsWidth)
                + Style.horizontalPanelPadding * 2
        )
    }

    /// Each as wide as its own text, up to the widest panel allowed
    private func fieldWidths(for content: Content) -> [CGFloat] {
        typealias Style = CandidateFilterPanelStyle
        return zip(
            fieldRows,
            [content.characterCountText, content.containsText]
        ).map { row, text in
            min(
                row.field.width(for: text),
                Style.maximumPanelWidth - Style.horizontalPanelPadding * 2
                    - Style.labelSpacing - row.label.frame.width
            )
        }
    }

    /// Places the items for `content` and returns the size of the panel
    private func layoutItems(for content: Content) -> NSSize {
        typealias Style = CandidateFilterPanelStyle
        let padding = Style.horizontalPanelPadding
        var y: CGFloat = 0
        for (row, fieldWidth) in zip(fieldRows, fieldWidths(for: content)) {
            row.field.frame = NSRect(
                x: padding,
                y: y,
                width: fieldWidth,
                height: Style.itemHeight
            )
            row.label.setFrameOrigin(NSPoint(
                x: row.field.frame.maxX + Style.labelSpacing,
                y: y + (Style.itemHeight - row.label.frame.height) / 2
            ))
            y += Style.itemHeight + Style.itemSpacing
        }
        for (index, typeButton) in typeButtons.enumerated() {
            let (row, column) = index
                .quotientAndRemainder(dividingBy: Self.typeColumnCount)
            typeButton.button.frame = NSRect(
                x: padding
                    + (typeButtonWidth + Style.itemSpacing) * CGFloat(column),
                y: y + (Style.itemHeight + Style.itemSpacing) * CGFloat(row),
                width: typeButtonWidth,
                height: Style.itemHeight
            )
        }
        return NSSize(
            width: width(for: content),
            height: ceil(typeButtons.last?.button.frame.maxY ?? y)
        )
    }

    private func configure(_ content: Content) {
        characterCountField.configure(
            text: content.characterCountText,
            isFocused: content.focusedItem == .characterCount
        )
        containsField.configure(
            text: content.containsText,
            isFocused: content.focusedItem == .contains
        )
        for (item, button) in typeButtons {
            button.configure(
                isSelected: content.selectedCharacterTypes.contains(item),
                isFocused: content.focusedItem == item
            )
        }
    }

    /// Beside `candidateFrame`; without candidates on screen the panel stays
    /// where it is, or opens at `inputFrame` when it is not shown yet
    func show(
        _ content: Content,
        beside candidateFrame: NSRect?,
        inputFrame: NSRect
    ) {
        let size = layoutItems(for: content)
        configure(content)
        let origin: NSPoint
        if let candidateFrame {
            origin = Self.origin(of: size, beside: candidateFrame)
        } else if panel.isVisible {
            origin = Self.origin(of: size, keeping: panel.frame)
        } else {
            origin = Self.origin(of: size, at: inputFrame)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        // Also stops the caret
        configure(Content())
    }

    func offsetHorizontally(by offset: CGFloat) {
        guard offset != 0 else { return }
        panel.setFrameOrigin(NSPoint(
            x: panel.frame.minX + offset,
            y: panel.frame.minY
        ))
    }

    private static func origin(
        of size: NSSize,
        beside anchorFrame: NSRect
    ) -> NSPoint {
        let origin = CandidateFilterPanelPlacement.origin(
            beside: rect(anchorFrame),
            panelWidth: size.width,
            panelHeight: size.height,
            visibleFrame: rect(visibleFrame(for: anchorFrame)),
            spacing: spacing
        )
        return NSPoint(x: origin.x, y: origin.y)
    }

    /// Where the panel is, moved left only when it grew past the screen
    private static func origin(
        of size: NSSize,
        keeping frame: NSRect
    ) -> NSPoint {
        let screenFrame = visibleFrame(for: frame)
        return NSPoint(
            x: max(
                min(frame.minX, screenFrame.maxX - size.width),
                screenFrame.minX
            ),
            y: frame.minY
        )
    }

    private static func origin(
        of size: NSSize,
        at inputFrame: NSRect
    ) -> NSPoint {
        let screenFrame = visibleFrame(for: inputFrame)
        let below = inputFrame.minY - spacing - size.height
        let y = below >= screenFrame.minY
            ? below
            : inputFrame.maxY + spacing
        return NSPoint(
            x: max(
                min(inputFrame.minX, screenFrame.maxX - size.width),
                screenFrame.minX
            ),
            y: max(min(y, screenFrame.maxY - size.height), screenFrame.minY)
        )
    }

    private static func visibleFrame(for frame: NSRect) -> NSRect {
        NSScreen.inputScreen(containing: frame)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    private static func rect(_ frame: NSRect) -> CandidateFilterPanelRect {
        CandidateFilterPanelRect(
            x: frame.minX,
            y: frame.minY,
            width: frame.width,
            height: frame.height
        )
    }
}
