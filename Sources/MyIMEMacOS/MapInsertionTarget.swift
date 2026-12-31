@preconcurrency import AppKit
import InputMethodKit
import MyIMECore

/// Where the URL of the Google Maps panel goes: the input target as it was
/// when the panel opened.
///
/// The panel takes the focus away, and the application may come back with
/// another field, tab or document that has the same range. So beyond what
/// `BookmarkInsertionContext` compares, the text selected, or the place of
/// the cursor on the screen, has to be known and be the same, together with
/// the window, the page and the text around as far as they are told
final class MapInsertionTarget {
    private struct Evidence {
        /// On the screen; nil where the application does not say
        let cursorFrame: NSRect?
        let before: String?
        let after: String?
        let length: Int
        let window: CGWindowID?
        let page: ActivePageTracker.State
    }

    /// The text looked at on each side of the cursor or the selection
    private static let surroundingLength = 32

    let context: BookmarkInsertionContext
    let applicationProcess: pid_t
    private weak var controller: InputController?
    private let evidence: Evidence

    /// Nil where the application does not tell enough to find the same
    /// place again
    init?(
        controller: InputController,
        client: any IMKTextInput,
        anchorFrame: NSRect,
        applicationProcess: pid_t
    ) {
        guard let context = BookmarkInsertionContext(
            client: client,
            anchorFrame: anchorFrame
        ) else { return nil }
        let evidence = Self.evidence(
            of: client,
            selection: context.selectedRange,
            process: applicationProcess
        )
        if context.replacesSelection {
            guard context.selectedText?.isEmpty == false else { return nil }
        } else {
            guard evidence.cursorFrame != nil else { return nil }
        }
        self.context = context
        self.controller = controller
        self.applicationProcess = applicationProcess
        self.evidence = evidence
    }

    /// Text tells the place from an empty one elsewhere at the same position
    var isKnownByText: Bool {
        context.replacesSelection
            || evidence.before?.isEmpty == false
            || evidence.after?.isEmpty == false
    }

    func belongs(to controller: InputController) -> Bool {
        self.controller === controller
    }

    /// The same input session, with nothing marked and nothing of what is
    /// known of the place changed
    func isUnchanged(in controller: InputController, client: any IMKTextInput) -> Bool {
        guard belongs(to: controller),
              context.matches(client),
              !Self.hasMarkedText(client) else { return false }
        if context.replacesSelection {
            guard context.selectedText != nil,
                  client.attributedSubstring(from: context.selectedRange)?.string
                    == context.selectedText else { return false }
        }
        let current = Self.evidence(
            of: client,
            selection: context.selectedRange,
            process: applicationProcess
        )
        return Self.isSamePlace(evidence.cursorFrame, current.cursorFrame)
            && (evidence.before == nil || evidence.before == current.before)
            && (evidence.after == nil || evidence.after == current.after)
            && evidence.length == current.length
            && evidence.window == current.window
            && evidence.page == current.page
    }

    private static func hasMarkedText(_ client: any IMKTextInput) -> Bool {
        let range = client.markedRange()
        return range.location != NSNotFound && range.length > 0
    }

    private static func isSamePlace(_ lhs: NSRect?, _ rhs: NSRect?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return abs(lhs.minX - rhs.minX) <= 1
            && abs(lhs.minY - rhs.minY) <= 1
            && abs(lhs.height - rhs.height) <= 1
    }

    private static func evidence(
        of client: any IMKTextInput,
        selection: NSRange,
        process: pid_t
    ) -> Evidence {
        // 0 stands for the cursor or the selection with nothing marked
        var cursorFrame = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &cursorFrame)
        let length = client.length()
        let start = max(selection.location - surroundingLength, 0)
        let end = NSMaxRange(selection)
        let hasLength = length != NSNotFound && length > 0
        return Evidence(
            cursorFrame: InputLocationCoordinator.isUsableLocation(cursorFrame)
                ? cursorFrame : nil,
            before: text(
                in: NSRange(location: start, length: selection.location - start),
                of: client
            ),
            after: hasLength && length > end
                ? text(
                    in: NSRange(location: end, length: min(surroundingLength, length - end)),
                    of: client
                )
                : nil,
            length: length,
            window: frontWindow(of: process),
            page: BrowserActivePageMonitor.shared.state(clientBundleIdentifier: nil)
        )
    }

    private static func text(in range: NSRange, of client: any IMKTextInput) -> String? {
        guard range.length > 0 else { return nil }
        return client.attributedSubstring(from: range)?.string
    }

    /// The number of the application's front window; its title is not read
    private static func frontWindow(of process: pid_t) -> CGWindowID? {
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []
        return windows.first {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == process
                && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }.flatMap {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
    }
}
