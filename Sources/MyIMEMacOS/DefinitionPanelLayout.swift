import AppKit

/// How large the panel of dictionary definitions is and where it goes
enum DefinitionPanelLayout {
    /// The same whatever the definitions are; longer ones scroll
    static let size = NSSize(width: 420, height: 420)
    private static let spacing: CGFloat = 8

    /// Where the panel goes without covering the input, its candidates or
    /// the panels to avoid, on the screen alone; smaller only on a screen
    /// smaller than the panel, and nil where there is no place for it
    static func frame(
        near reference: NSRect,
        avoiding frames: [NSRect],
        in visible: NSRect
    ) -> NSRect? {
        let size = NSSize(
            width: min(Self.size.width, visible.width),
            height: min(Self.size.height, visible.height)
        )
        guard frames.isEmpty else {
            return BookmarkPanelLayout.freeOrigin(
                for: size,
                near: reference,
                avoiding: frames + [reference],
                in: visible
            ).map { NSRect(origin: $0, size: size) }
        }

        let x = min(max(reference.minX, visible.minX), visible.maxX - size.width)
        let above = max(reference.maxY + spacing, visible.minY)
        if above + size.height <= visible.maxY {
            return NSRect(origin: NSPoint(x: x, y: above), size: size)
        }
        let below = min(reference.minY - spacing, visible.maxY) - size.height
        if below >= visible.minY {
            return NSRect(origin: NSPoint(x: x, y: below), size: size)
        }
        let right = reference.maxX + spacing
        let left = reference.minX - spacing - size.width
        let y = min(
            max(reference.maxY - size.height, visible.minY),
            visible.maxY - size.height
        )
        return [right, left].first(where: {
            $0 >= visible.minX && $0 + size.width <= visible.maxX
        }).map { NSRect(origin: NSPoint(x: $0, y: y), size: size) }
    }
}
