import AppKit
import MyIMECore

/// Where a candidate panel goes when it is laid out with other panels
/// instead of on its own near the input
struct CandidatePanelPlacement: Equatable {
    var topLeft: NSPoint
    var maximumWidth: CGFloat
    /// Which side of the panel its caption goes, away from the input
    var isCaptionBelow: Bool
}

/// Lays out the lists shown of the ⌥B search, none to two, with the
/// conversion panels as one group before any of them is shown, so none
/// covers another or the input. Four rows are counted for every list, so
/// fewer or more pages do not move them up or down
enum BookmarkPanelLayout {
    static let spacing: CGFloat = 8
    /// Lists narrower than this no longer tell one title from another
    private static let minimumWidth: CGFloat = 120

    struct Request {
        var visibleFrame: NSRect
        /// Where text is typed
        var inputFrames: [NSRect]
        /// The conversion panels, which stand in one row
        var groupFrames: [NSRect]
        /// The top of the rows of the conversion panels
        var groupTop: CGFloat?
        /// False beside an entry being registered, which keeps its place
        var movesGroup: Bool
        /// Panels that belong to no row, such as the symbol tips
        var otherFrames: [NSRect]
        var rowsHeight: CGFloat
        /// With the space before it; 0 without a caption
        var captionHeight: CGFloat
        /// Of the lists shown, from the left; a hidden one takes no room
        var widths: [CGFloat]
    }

    struct Result {
        /// How far the conversion panels move aside
        var groupOffset: CGFloat
        /// One for each of the widths
        var lists: [CandidatePanelPlacement]
    }

    /// The width the lists take in one row
    static func rowWidth(_ widths: [CGFloat]) -> CGFloat {
        widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0))
    }

    static func resolve(_ request: Request) -> Result {
        let visible = request.visibleFrame
        // With no list, only the conversion panels are kept in the screen
        guard !request.widths.isEmpty else {
            let group = request.movesGroup ? union(request.groupFrames) : nil
            return Result(
                groupOffset: group.map { groupOffset($0, reservingRight: 0, in: visible) } ?? 0,
                lists: []
            )
        }
        let widths = shrunk(request.widths, toFit: visible.width)
        let listsWidth = rowWidth(widths)
        let input = union(request.inputFrames) ?? NSRect(origin: visible.origin, size: .zero)
        let row = rowStart(request, input: input)

        guard let group = union(request.groupFrames) else {
            let x = clamp(input.minX, visible.minX, visible.maxX - listsWidth)
            if isFree(request, x: x, top: row.top, isBelow: row.isBelow, widths: widths, group: nil) {
                return result(x: x, top: row.top, isBelow: row.isBelow, widths: widths, groupOffset: 0)
            }
            return tiers(request, input: input, row: row, widths: widths, group: nil, groupOffset: 0)
        }

        // Beside the conversion panels, all of them moved into the screen
        // together when the right side is too narrow
        if request.movesGroup {
            let offset = groupOffset(group, reservingRight: spacing + listsWidth, in: visible)
            let moved = group.offsetBy(dx: offset, dy: 0)
            let x = moved.maxX + spacing
            if isFree(request, x: x, top: row.top, isBelow: row.isBelow, widths: widths, group: moved) {
                return result(x: x, top: row.top, isBelow: row.isBelow, widths: widths, groupOffset: offset)
            }
        } else {
            for x in [group.maxX + spacing, group.minX - spacing - listsWidth]
            where isFree(request, x: x, top: row.top, isBelow: row.isBelow, widths: widths, group: group) {
                return result(x: x, top: row.top, isBelow: row.isBelow, widths: widths, groupOffset: 0)
            }
        }

        let offset = request.movesGroup ? groupOffset(group, reservingRight: 0, in: visible) : 0
        return tiers(
            request,
            input: input,
            row: row,
            widths: widths,
            group: group.offsetBy(dx: offset, dy: 0),
            groupOffset: offset
        )
    }

    /// Too wide for one row: the lists go in a row of their own under or
    /// over the conversion panels and the input
    private static func tiers(
        _ request: Request,
        input: NSRect,
        row: (top: CGFloat, isBelow: Bool),
        widths: [CGFloat],
        group: NSRect?,
        groupOffset: CGFloat
    ) -> Result {
        let visible = request.visibleFrame
        let occupied = union([input] + request.otherFrames + [group].compactMap { $0 }) ?? input
        let x = clamp(
            (group ?? input).minX,
            visible.minX,
            visible.maxX - rowWidth(widths)
        )
        let below = occupied.minY - spacing
        let above = occupied.maxY + spacing + request.rowsHeight
        // On the side the conversion panels are on first
        for isBelow in [row.isBelow, !row.isBelow] {
            let top = isBelow ? below : above
            if isFree(request, x: x, top: top, isBelow: isBelow, widths: widths, group: group) {
                return result(x: x, top: top, isBelow: isBelow, widths: widths, groupOffset: groupOffset)
            }
        }
        // No height for another row either: narrower beside the group
        if let group, request.movesGroup {
            let count = CGFloat(widths.count)
            let width = (visible.width - group.width - spacing * count) / count
            if width >= minimumWidth {
                let narrow = widths.map { min($0, width) }
                let offset = Self.groupOffset(
                    group,
                    reservingRight: spacing + rowWidth(narrow),
                    in: visible
                )
                return result(
                    x: group.maxX + offset + spacing,
                    top: row.top,
                    isBelow: row.isBelow,
                    widths: narrow,
                    groupOffset: groupOffset + offset
                )
            }
        }
        // A screen with no free place at all: inside it, on the roomier side
        let isBelow = occupied.minY - visible.minY >= visible.maxY - occupied.maxY
        return result(
            x: x,
            top: clamp(
                isBelow ? below : above,
                visible.minY + request.rowsHeight,
                visible.maxY
            ),
            isBelow: isBelow,
            widths: widths,
            groupOffset: groupOffset
        )
    }

    /// The top of the rows, that of the conversion panels while they are
    /// shown and otherwise the one they would have at the input
    private static func rowStart(
        _ request: Request,
        input: NSRect
    ) -> (top: CGFloat, isBelow: Bool) {
        if let top = request.groupTop {
            return (top, top <= input.midY)
        }
        let below = input.minY - spacing
        if below - request.rowsHeight - request.captionHeight >= request.visibleFrame.minY {
            return (below, true)
        }
        return (
            min(input.maxY + spacing + request.rowsHeight, request.visibleFrame.maxY),
            false
        )
    }

    private static func isFree(
        _ request: Request,
        x: CGFloat,
        top: CGFloat,
        isBelow: Bool,
        widths: [CGFloat],
        group: NSRect?
    ) -> Bool {
        let frame = NSRect(
            x: x,
            y: top - request.rowsHeight - (isBelow ? request.captionHeight : 0),
            width: rowWidth(widths),
            height: request.rowsHeight + request.captionHeight
        )
        return request.visibleFrame.insetBy(dx: -0.5, dy: -0.5).contains(frame)
            && (request.inputFrames + request.otherFrames + [group].compactMap { $0 })
                .allSatisfy { !$0.intersects(frame) }
    }

    private static func result(
        x: CGFloat,
        top: CGFloat,
        isBelow: Bool,
        widths: [CGFloat],
        groupOffset: CGFloat
    ) -> Result {
        var nextX = x
        var lists: [CandidatePanelPlacement] = []
        for width in widths {
            lists.append(CandidatePanelPlacement(
                topLeft: NSPoint(x: nextX, y: top),
                maximumWidth: width,
                isCaptionBelow: isBelow
            ))
            nextX += width + spacing
        }
        return Result(groupOffset: groupOffset, lists: lists)
    }

    private static func groupOffset(
        _ group: NSRect,
        reservingRight width: CGFloat,
        in visible: NSRect
    ) -> CGFloat {
        HorizontalPanelGroupPlacement.offset(
            groupMinX: group.minX,
            groupMaxX: group.maxX,
            visibleMinX: visible.minX,
            visibleMaxX: visible.maxX,
            reservedRightWidth: width
        )
    }

    private static func shrunk(
        _ widths: [CGFloat],
        toFit width: CGFloat
    ) -> [CGFloat] {
        guard rowWidth(widths) > width else { return widths }
        let count = CGFloat(widths.count)
        let share = max((width - spacing * (count - 1)) / count, 0)
        return widths.map { min($0, share) }
    }

    private static func union(_ frames: [NSRect]) -> NSRect? {
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), max(lower, upper))
    }

    // MARK: Moving across panels

    /// The panel left or right of one: the next in its row, and from the
    /// end of a row the first of the one under it, as text is read
    static func neighbor(
        of current: Int,
        in frames: [NSRect],
        movingRight: Bool
    ) -> Int? {
        let byTop = frames.indices.sorted { frames[$0].maxY > frames[$1].maxY }
        var rows: [[Int]] = []
        for index in byTop {
            // Panels of one row have the same top; the tops of two rows
            // are farther apart than a row of the shortest panel
            if let first = rows.last?.first,
               frames[first].maxY - frames[index].maxY < CandidatePanelItemStyle.height {
                rows[rows.count - 1].append(index)
            } else {
                rows.append([index])
            }
        }
        let order = rows.flatMap { row in
            row.sorted { frames[$0].minX < frames[$1].minX }
        }
        guard let position = order.firstIndex(of: current) else { return nil }
        let next = position + (movingRight ? 1 : -1)
        return order.indices.contains(next) ? order[next] : nil
    }

    // MARK: Previews

    /// The place nearest to `reference` where a panel covers none of
    /// `frames`; nil when the screen has none
    static func freeOrigin(
        for size: NSSize,
        near reference: NSRect,
        avoiding frames: [NSRect],
        in visible: NSRect
    ) -> NSPoint? {
        let anchors = [reference] + frames
        let xs = anchors.flatMap {
            [$0.maxX + spacing, $0.minX - spacing - size.width, $0.minX]
        } + [visible.minX, visible.maxX - size.width]
        let ys = anchors.flatMap {
            [$0.maxY - size.height, $0.minY - spacing - size.height, $0.maxY + spacing]
        } + [visible.minY, visible.maxY - size.height]
        let bounds = visible.insetBy(dx: -0.5, dy: -0.5)
        // The space kept from other panels, less what rounding may take
        let obstacles = frames.map { $0.insetBy(dx: 0.5 - spacing, dy: 0.5 - spacing) }
        var best: (origin: NSPoint, gap: CGFloat, distance: CGFloat)?
        for x in xs {
            for y in ys {
                let frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
                guard bounds.contains(frame),
                      obstacles.allSatisfy({ !$0.intersects(frame) }) else { continue }
                let gap = hypot(
                    max(frame.minX - reference.maxX, reference.minX - frame.maxX, 0),
                    max(frame.minY - reference.maxY, reference.minY - frame.maxY, 0)
                )
                let distance = hypot(
                    frame.midX - reference.midX,
                    frame.maxY - reference.maxY
                )
                if best == nil || gap < best!.gap - 0.5
                    || (abs(gap - best!.gap) <= 0.5 && distance < best!.distance) {
                    best = (frame.origin, gap, distance)
                }
            }
        }
        return best?.origin
    }
}
