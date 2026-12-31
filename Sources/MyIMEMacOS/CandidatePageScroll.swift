import AppKit

/// Turns vertical scrolling over a list into single page turns
///
/// A trackpad turns a page for each stretch the fingers move, never by the
/// momentum after them, and a wheel for each notch; both wait a little
/// between pages, so one gesture does not run through all of them
struct CandidatePageScroll {
    private static let pageDistance: CGFloat = 40
    private static let minimumInterval: TimeInterval = 0.12
    /// Scrolling that stopped this long starts over
    private static let gestureTimeout: TimeInterval = 0.3

    private var distance: CGFloat = 0
    private var lastEvent: TimeInterval = 0
    private var lastTurn: TimeInterval = 0

    /// 1 for the next page, -1 for the previous one, nil for neither
    mutating func pageOffset(for event: NSEvent) -> Int? {
        guard event.momentumPhase.isEmpty else { return nil }
        if event.phase.contains(.began)
            || event.timestamp - lastEvent > Self.gestureTimeout {
            distance = 0
        }
        lastEvent = event.timestamp
        let delta = event.scrollingDeltaY
        guard abs(delta) > abs(event.scrollingDeltaX) else { return nil }
        if distance * delta < 0 { distance = 0 }
        distance += event.hasPreciseScrollingDeltas
            ? delta
            : (delta < 0 ? -Self.pageDistance : Self.pageDistance)
        guard abs(distance) >= Self.pageDistance else { return nil }
        distance = 0
        guard event.timestamp - lastTurn >= Self.minimumInterval else { return nil }
        lastTurn = event.timestamp
        // The content goes up toward the next page
        return delta < 0 ? 1 : -1
    }
}

/// The rows of a candidate panel, which scroll by whole pages
final class CandidatePageScrollView: NSScrollView {
    var onPageScroll: ((Int) -> Void)?
    private var pageTurns = CandidatePageScroll()

    override func scrollWheel(with event: NSEvent) {
        guard let onPageScroll,
              let offset = pageTurns.pageOffset(for: event) else { return }
        onPageScroll(offset)
    }
}

final class CandidatePageStackView: NSStackView {
    var onPageScroll: ((Int) -> Void)?
    private var pageTurns = CandidatePageScroll()

    override func scrollWheel(with event: NSEvent) {
        guard let onPageScroll,
              let offset = pageTurns.pageOffset(for: event) else { return }
        onPageScroll(offset)
    }
}
