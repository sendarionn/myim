@preconcurrency import AppKit
import MyIMECore

private enum CandidateFilterPanelStyle {
    static let font = CandidatePanelItemStyle.font
    static let panelPadding: CGFloat = 6
    static let itemSpacing: CGFloat = 2
    static let labelSpacing: CGFloat = 4
    static let textPadding: CGFloat = 6
    /// Kept around each item for the frame shown while the keys go to it
    static let focusInset: CGFloat = 3
    static let characterCountWidth: CGFloat = 60
    static let containsWidth: CGFloat = 160
    static let textHeight = ceil(font.ascender - font.descender + font.leading)
    static let itemHeight = textHeight + (3 + focusInset) * 2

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
    private let caretView = CandidateInlineCaretView()
    private let clipView = NSView()
    private var isFocused = false

    init(accessibilityLabel: String) {
        super.init(frame: .zero)
        label.font = CandidateFilterPanelStyle.font
        label.lineBreakMode = .byTruncatingHead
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
    private let typeButtons: [(item: CandidateFilterItem, button: CandidateFilterTypeButton)] = [
        (.kanji, CandidateFilterTypeButton(title: "漢字")),
        (.hiragana, CandidateFilterTypeButton(title: "ひらがな")),
        (.katakana, CandidateFilterTypeButton(title: "カタカナ")),
        (.alphanumeric, CandidateFilterTypeButton(title: "英数字"))
    ]

    override init() {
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
        panel.setContentSize(layoutItems())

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

    /// Returns the size of the panel, which does not change with the text
    private func layoutItems() -> NSSize {
        typealias Style = CandidateFilterPanelStyle
        let padding = Style.panelPadding
        var y = padding
        var width: CGFloat = 0
        for (field, fieldWidth, title) in [
            (characterCountField, Style.characterCountWidth, "文字"),
            (containsField, Style.containsWidth, "を含む")
        ] {
            field.frame = NSRect(
                x: padding,
                y: y,
                width: fieldWidth,
                height: Style.itemHeight
            )
            let label = NSTextField(labelWithString: title)
            label.font = Style.font
            let labelSize = label.fittingSize
            label.frame = NSRect(
                x: field.frame.maxX + Style.labelSpacing,
                y: y + (Style.itemHeight - labelSize.height) / 2,
                width: ceil(labelSize.width),
                height: labelSize.height
            )
            contentView.addSubview(field)
            contentView.addSubview(label)
            width = max(width, label.frame.maxX)
            y += Style.itemHeight + Style.itemSpacing
        }
        var x = padding
        for (_, button) in typeButtons {
            button.frame = NSRect(
                x: x,
                y: y,
                width: Style.textWidth(button.title)
                    + (Style.textPadding + Style.focusInset) * 2,
                height: Style.itemHeight
            )
            contentView.addSubview(button)
            x = button.frame.maxX + Style.itemSpacing
        }
        width = max(width, x - Style.itemSpacing)
        return NSSize(
            width: ceil(width + padding),
            height: ceil(y + Style.itemHeight + padding)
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
        configure(content)
        if let candidateFrame {
            place(beside: candidateFrame)
        } else if !panel.isVisible {
            place(at: inputFrame)
        }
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

    private func place(beside anchorFrame: NSRect) {
        let visibleFrame = Self.visibleFrame(for: anchorFrame)
        let origin = CandidateFilterPanelPlacement.origin(
            beside: Self.rect(anchorFrame),
            panelWidth: panel.frame.width,
            panelHeight: panel.frame.height,
            visibleFrame: Self.rect(visibleFrame),
            spacing: Self.spacing
        )
        panel.setFrameOrigin(NSPoint(x: origin.x, y: origin.y))
    }

    private func place(at inputFrame: NSRect) {
        let visibleFrame = Self.visibleFrame(for: inputFrame)
        let size = panel.frame.size
        let below = inputFrame.minY - Self.spacing - size.height
        let y = below >= visibleFrame.minY
            ? below
            : inputFrame.maxY + Self.spacing
        panel.setFrameOrigin(NSPoint(
            x: max(
                min(inputFrame.minX, visibleFrame.maxX - size.width),
                visibleFrame.minX
            ),
            y: max(min(y, visibleFrame.maxY - size.height), visibleFrame.minY)
        ))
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
