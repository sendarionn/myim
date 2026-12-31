@preconcurrency import AppKit
import MyIMECore

final class SecondaryCandidatePanelController {
    private static let spacing: CGFloat = 6
    private static let guideSpacing: CGFloat = 4
    private static let itemHeight = CandidatePanelItemStyle.height
    private let panel: NSPanel
    private let guidePanel: NSPanel
    private let stackView: CandidatePageStackView
    private let guideLabel: NSTextField

    var visibleFrame: NSRect? {
        guard panel.isVisible else { return nil }
        return guidePanel.isVisible
            ? panel.frame.union(guidePanel.frame)
            : panel.frame
    }

    /// The rows alone, without the guide
    var rowsFrame: NSRect? { panel.isVisible ? panel.frame : nil }

    /// Given the row clicked; without it a click does nothing
    var onRowClick: ((Int) -> Void)?

    /// Given 1 to go to the next page and -1 to the previous one
    var onPageScroll: ((Int) -> Void)? {
        get { stackView.onPageScroll }
        set { stackView.onPageScroll = newValue }
    }

    func contains(screenPoint: NSPoint) -> Bool {
        visibleFrame?.contains(screenPoint) ?? false
    }

    var isVisible: Bool { panel.isVisible }
    var panelWidth: CGFloat { panel.frame.width }
    var spacingFromCandidatePanel: CGFloat { Self.spacing }

    func offsetHorizontally(by offset: CGFloat) {
        guard offset != 0 else { return }
        panel.setFrameOrigin(NSPoint(
            x: panel.frame.minX + offset,
            y: panel.frame.minY
        ))
        if guidePanel.isVisible {
            guidePanel.setFrameOrigin(NSPoint(
                x: guidePanel.frame.minX + offset,
                y: guidePanel.frame.minY
            ))
        }
    }

    func rowFrame(at index: Int) -> NSRect? {
        guard stackView.arrangedSubviews.indices.contains(index) else {
            return nil
        }
        stackView.layoutSubtreeIfNeeded()
        let row = stackView.arrangedSubviews[index]
        let windowFrame = row.convert(row.bounds, to: nil)
        return panel.convertToScreen(windowFrame)
    }

    init() {
        panel = PassiveInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 80),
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
        stackView = CandidatePageStackView()
        guideLabel = NSTextField(labelWithString: "")
        panel.applyInputPanelStyle()
        guidePanel.applyInputPanelStyle()
        panel.becomesKeyOnlyIfNeeded = true
        guidePanel.becomesKeyOnlyIfNeeded = true
        stackView.wantsLayer = true
        stackView.layer?.cornerRadius = 0
        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = CandidatePanelItemStyle.spacing
        stackView.edgeInsets = NSEdgeInsets(
            top: 0,
            left: 0,
            bottom: 0,
            right: 0
        )
        panel.contentView = stackView

        guideLabel.font = PanelShortcutGuideStyle.font
        guideLabel.textColor = PanelShortcutGuideStyle.color
        guideLabel.lineBreakMode = .byClipping
        let guideContentView = NSView()
        guideContentView.addSubview(guideLabel)
        guidePanel.contentView = guideContentView
    }

    func show(
        candidates: [FuzzyCandidate],
        selectedIndex: Int?,
        near anchorFrame: NSRect,
        avoidingFrames: [NSRect] = [],
        isAccented: Bool = false,
        prepareAnchor: ((CGFloat, CGFloat) -> NSRect)? = nil
    ) {
        stackView.layer?.borderWidth = isAccented ? 2 : 0
        stackView.layer?.borderColor = isAccented
            ? NSColor.controlAccentColor.cgColor
            : NSColor.clear.cgColor
        let screen = NSScreen.inputScreen(containing: anchorFrame)
        let visibleFrame = screen?.visibleFrame ?? anchorFrame
        let visibleCandidates = Array(
            candidates.prefix(CandidatePanelItemStyle.maximumVisibleCount)
        )

        let itemWidths = visibleCandidates.map(itemWidth)
        let availableWidth = min(
            CandidatePanelItemStyle.maximumPanelWidth
                - stackView.edgeInsets.left
                - stackView.edgeInsets.right,
            visibleFrame.width
        )
        let targetWidth = min(
            packedTargetWidth(
                itemWidths: itemWidths,
                availableWidth: availableWidth
            ),
            availableWidth
        )
        updateCandidateRows(
            visibleCandidates,
            width: targetWidth,
            selectedIndex: selectedIndex
        )

        stackView.layoutSubtreeIfNeeded()
        let fittingSize = stackView.fittingSize
        panel.setContentSize(NSSize(
            width: min(
                fittingSize.width,
                CandidatePanelItemStyle.maximumPanelWidth
            ),
            height: fittingSize.height
        ))

        let preparedAnchor = prepareAnchor?(
            panel.frame.width,
            Self.spacing
        ) ?? anchorFrame
        positionPanels(
            near: preparedAnchor,
            visibleFrame: visibleFrame,
            hasGuide: false,
            avoidingFrames: avoidingFrames
        )
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        guidePanel.orderOut(nil)
    }

    private func itemWidth(for fuzzyCandidate: FuzzyCandidate) -> CGFloat {
        let text = fuzzyCandidate.storageText
        let textWidth = ceil((text as NSString).size(
            withAttributes: [.font: CandidatePanelItemStyle.font]
        ).width)
        return min(
            max(
                textWidth + CandidatePanelItemStyle.horizontalPadding * 2,
                CandidatePanelItemStyle.minimumWidth
            ),
            CandidatePanelItemStyle.maximumWidth
        )
    }

    private func packedTargetWidth(
        itemWidths: [CGFloat],
        availableWidth: CGFloat
    ) -> CGFloat {
        guard !itemWidths.isEmpty else {
            return CandidatePanelItemStyle.minimumWidth
        }
        return min(
            availableWidth,
            itemWidths.max() ?? CandidatePanelItemStyle.minimumWidth
        )
    }

    private func updateCandidateRows(
        _ candidates: [FuzzyCandidate],
        width: CGFloat,
        selectedIndex: Int?
    ) {
        while stackView.arrangedSubviews.count > candidates.count {
            guard let last = stackView.arrangedSubviews.last else { break }
            stackView.removeArrangedSubview(last)
            last.removeFromSuperview()
        }
        while stackView.arrangedSubviews.count < candidates.count {
            stackView.addArrangedSubview(CandidatePanelRowView(frame: .zero))
        }
        for (index, fuzzyCandidate) in candidates.enumerated() {
            guard let row = stackView.arrangedSubviews[index]
                as? CandidatePanelRowView else { continue }
            row.onClick = onRowClick.map { handler in { handler(index) } }
            row.setFixedSize(width: width, height: Self.itemHeight)
            row.configure(
                text: fuzzyCandidate.storageText,
                isSelected: index == selectedIndex
            )
        }
    }

    /// Highlights a row of the page shown without moving the panel
    func select(index: Int) {
        for (row, view) in stackView.arrangedSubviews.enumerated() {
            (view as? CandidatePanelRowView)?.updateSelection(row == index)
        }
    }

    /// Removes the highlight without moving or redrawing the panel
    func clearSelection() {
        stackView.arrangedSubviews
            .compactMap { $0 as? CandidatePanelRowView }
            .forEach { $0.updateSelection(false) }
    }

    func hide() {
        panel.orderOut(nil)
        guidePanel.orderOut(nil)
    }

    func reposition(
        near anchorFrame: NSRect,
        avoidingFrames: [NSRect] = []
    ) {
        guard panel.isVisible else { return }
        let screen = NSScreen.inputScreen(containing: anchorFrame)
        positionPanels(
            near: anchorFrame,
            visibleFrame: screen?.visibleFrame ?? anchorFrame,
            hasGuide: guidePanel.isVisible,
            avoidingFrames: avoidingFrames
        )
    }

    private func positionPanels(
        near anchorFrame: NSRect,
        visibleFrame: NSRect,
        hasGuide: Bool,
        avoidingFrames: [NSRect]
    ) {
        let rightX = anchorFrame.maxX + Self.spacing
        let rightSpace = max(visibleFrame.maxX - rightX, 0)
        let panelX: CGFloat
        if rightX + panel.frame.width <= visibleFrame.maxX {
            panelX = rightX
        } else {
            panel.setFrame(
                NSRect(
                    x: rightX,
                    y: panel.frame.minY,
                    width: rightSpace,
                    height: panel.frame.height
                ),
                display: false
            )
            panelX = rightX
        }
        let alignedPanelY = min(
            max(anchorFrame.maxY - panel.frame.height, visibleFrame.minY),
            visibleFrame.maxY - panel.frame.height
        )
        let panelY = nonOverlappingY(
            preferredY: alignedPanelY,
            panelX: panelX,
            visibleFrame: visibleFrame,
            avoidingFrames: avoidingFrames
        )
        panel.setFrameOrigin(NSPoint(
            x: panelX,
            y: panelY
        ))
        guard hasGuide else { return }
        guidePanel.setFrameOrigin(guideOrigin(
            visibleFrame: visibleFrame,
            avoidingFrames: [panel.frame] + avoidingFrames
        ))
    }

    private func guideOrigin(
        visibleFrame: NSRect,
        avoidingFrames: [NSRect]
    ) -> NSPoint {
        let size = guidePanel.frame.size
        let alignedX = min(
            max(panel.frame.minX, visibleFrame.minX),
            visibleFrame.maxX - size.width
        )
        let preferred = NSPoint(
            x: alignedX,
            y: panel.frame.minY - Self.guideSpacing - size.height
        )
        let rawCandidates = [preferred]
            + avoidingFrames.flatMap { avoided in
                [
                    NSPoint(
                        x: alignedX,
                        y: avoided.minY - Self.guideSpacing - size.height
                    ),
                    NSPoint(
                        x: alignedX,
                        y: avoided.maxY + Self.guideSpacing
                    ),
                    NSPoint(
                        x: avoided.minX - Self.guideSpacing - size.width,
                        y: panel.frame.minY
                    ),
                    NSPoint(
                        x: avoided.maxX + Self.guideSpacing,
                        y: panel.frame.minY
                    )
                ]
            }
        let candidates = rawCandidates.filter { origin in
            visibleFrame.contains(NSRect(origin: origin, size: size))
        }
        let ranked = candidates.sorted { lhs, rhs in
            let lhsFrame = NSRect(origin: lhs, size: size)
            let rhsFrame = NSRect(origin: rhs, size: size)
            let lhsOverlap = overlapArea(
                frame: lhsFrame,
                avoidingFrames: avoidingFrames
            )
            let rhsOverlap = overlapArea(
                frame: rhsFrame,
                avoidingFrames: avoidingFrames
            )
            if lhsOverlap != rhsOverlap { return lhsOverlap < rhsOverlap }
            return hypot(lhs.x - preferred.x, lhs.y - preferred.y)
                < hypot(rhs.x - preferred.x, rhs.y - preferred.y)
        }
        if let origin = ranked.first { return origin }
        return NSPoint(
            x: min(max(preferred.x, visibleFrame.minX), visibleFrame.maxX - size.width),
            y: min(max(preferred.y, visibleFrame.minY), visibleFrame.maxY - size.height)
        )
    }

    private func overlapArea(
        frame: NSRect,
        avoidingFrames: [NSRect]
    ) -> CGFloat {
        avoidingFrames.reduce(0) { result, avoided in
            let intersection = frame.intersection(avoided)
            return result + max(intersection.width, 0)
                * max(intersection.height, 0)
        }
    }

    private func nonOverlappingY(
        preferredY: CGFloat,
        panelX: CGFloat,
        visibleFrame: NSRect,
        avoidingFrames: [NSRect]
    ) -> CGFloat {
        let size = panel.frame.size
        let preferredFrame = NSRect(
            x: panelX,
            y: preferredY,
            width: size.width,
            height: size.height
        )
        guard avoidingFrames.contains(where: preferredFrame.intersects) else {
            return preferredY
        }
        let candidates = avoidingFrames.flatMap { avoided in
            [
                avoided.maxY + Self.guideSpacing,
                avoided.minY - Self.guideSpacing - size.height
            ]
        }.filter { y in
            y >= visibleFrame.minY
                && y + size.height <= visibleFrame.maxY
        }
        return candidates.min { lhs, rhs in
            let lhsFrame = NSRect(
                x: panelX,
                y: lhs,
                width: size.width,
                height: size.height
            )
            let rhsFrame = NSRect(
                x: panelX,
                y: rhs,
                width: size.width,
                height: size.height
            )
            let lhsOverlap = avoidingFrames.filter(lhsFrame.intersects).count
            let rhsOverlap = avoidingFrames.filter(rhsFrame.intersects).count
            return lhsOverlap == rhsOverlap
                ? abs(lhs - preferredY) < abs(rhs - preferredY)
                : lhsOverlap < rhsOverlap
        } ?? preferredY
    }
}
