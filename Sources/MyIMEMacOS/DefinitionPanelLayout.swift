import AppKit

/// How large the panel of dictionary definitions is and where it goes
enum DefinitionPanelLayout {
    /// The width keeps the lines easy to read; longer definitions scroll
    static let maximumSize = NSSize(width: 420, height: 560)
    /// The least of definitions that do not fit worth showing beside the
    /// input before looking for a place with more room
    private static let comfortableHeight: CGFloat = 300
    private static let minimumHeight: CGFloat = 80
    private static let spacing: CGFloat = 8

    /// The size the text takes in the text view, with its lines wrapped only
    /// where they pass `maximumWidth`. Text that goes past the maximum
    /// height is measured no further than that takes
    static func contentSize(
        of text: NSAttributedString,
        inset: NSSize,
        lineFragmentPadding: CGFloat,
        maximumWidth: CGFloat
    ) -> NSSize {
        // More characters than the panel can hold of the narrowest letters
        let measuredLength = 6_000
        let measured = text.length > measuredLength
            ? text.attributedSubstring(from: NSRange(location: 0, length: measuredLength))
            : text
        let margin = (inset.width + lineFragmentPadding) * 2
        let unwrapped = measured.boundingRect(
            with: NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            ),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        // A point to spare, so rounding does not wrap the longest line
        let width = min(ceil(unwrapped.maxX) + 1 + margin, maximumWidth)

        // Laid out as the text view does
        let storage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        let container = NSTextContainer(size: NSSize(
            width: max(width - inset.width * 2, 1),
            height: 0
        ))
        container.lineFragmentPadding = lineFragmentPadding
        layoutManager.textContainer = container
        storage.addTextLayoutManager(layoutManager)
        storage.attributedString = measured
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        let height = layoutManager.usageBoundsForTextContainer.maxY
        return NSSize(width: width, height: ceil(height) + inset.height * 2)
    }

    /// Where definitions of this size go without covering the input, its
    /// candidates or the panels to avoid, on the screen alone; made lower
    /// where there is not enough room, and nil where there is none
    static func frame(
        for contentSize: NSSize,
        near reference: NSRect,
        avoiding frames: [NSRect],
        in visible: NSRect
    ) -> NSRect? {
        let size = NSSize(
            width: min(contentSize.width, maximumSize.width, visible.width),
            height: min(contentSize.height, maximumSize.height, visible.height)
        )
        guard frames.isEmpty else {
            let heights = [size.height] + [420, 300, 200, 120].filter { $0 < size.height }
            for height in heights {
                let size = NSSize(width: size.width, height: height)
                if let origin = BookmarkPanelLayout.freeOrigin(
                    for: size,
                    near: reference,
                    avoiding: frames + [reference],
                    in: visible
                ) {
                    return NSRect(origin: origin, size: size)
                }
            }
            return nil
        }

        let above = visible.maxY - reference.maxY - spacing
        let below = reference.minY - spacing - visible.minY
        let largest = max(above, below)
        let x = min(max(reference.minX, visible.minX), visible.maxX - size.width)
        func vertical(_ height: CGFloat) -> NSRect {
            let y = above >= height
                ? max(reference.maxY + spacing, visible.minY)
                : min(reference.minY - spacing, visible.maxY) - height
            return NSRect(x: x, y: y, width: size.width, height: height)
        }
        if largest >= min(size.height, comfortableHeight) {
            return vertical(min(size.height, largest))
        }
        let right = reference.maxX + spacing
        let left = reference.minX - spacing - size.width
        if let beside = [right, left].first(where: {
            $0 >= visible.minX && $0 + size.width <= visible.maxX
        }) {
            let y = min(
                max(reference.maxY - size.height, visible.minY),
                visible.maxY - size.height
            )
            return NSRect(x: beside, y: y, width: size.width, height: size.height)
        }
        guard largest >= min(size.height, minimumHeight) else { return nil }
        return vertical(min(size.height, largest))
    }
}
