import AppKit
import InputMethodKit
import MyIMECore

/// The text a reconversion began from, listed first among the candidates of
/// the input it is converted from and not once that input is edited
struct ListedReconversionOriginal {
    let text: String
    let input: String
}

/// The conversion committed last and where in the document it went, kept
/// only in memory so its candidates can be opened again
///
/// The application is not asked where the text went, since it may answer
/// before it has taken the text: the range follows from the marked text the
/// candidate replaced, and is compared with the document when the
/// candidates are opened again
final class RecentCommit {
    /// What the candidate was chosen from, in the order it was shown
    struct Conversion {
        let input: String
        let skkComposition: SKKComposition?
        let candidates: CandidateSession
        let fuzzyCandidates: FuzzyCandidateSession
        /// Where it was a reconversion, the text listed first in it
        let listedOriginal: ListedReconversionOriginal?
    }

    /// The text looked at before the committed one, in UTF-16 units
    private static let precedingLength = 16

    let text: String
    /// In UTF-16 units, as the input target counts
    let range: NSRange
    let conversion: Conversion
    /// The input of the session once the commit had emptied it
    let inputRevision: UInt

    private weak var clientObject: AnyObject?
    private let bundleIdentifier: String
    /// Nil at the start of the text or where the application does not say
    private let precedingText: String?
    private let clickCount: UInt32

    /// The place the text is about to go
    struct Place {
        fileprivate let location: Int
        fileprivate let clientObject: AnyObject
        fileprivate let bundleIdentifier: String
        fileprivate let precedingText: String?
        fileprivate let clickCount: UInt32

        /// Read before the text goes in; nil where the marked text it
        /// replaces is not told
        init?(client: any IMKTextInput, markedRange: NSRange) {
            guard markedRange.location != NSNotFound, markedRange.length > 0,
                  let bundleIdentifier = client.bundleIdentifier() else { return nil }
            // Right after a change of the field, the marked range can still be
            // counted from the cursor of the one before. Marked text told as
            // selected whole gives its place, which is taken where the two
            // differ; it is compared with the document before the
            // candidates are opened
            let selectedRange = client.selectedRange()
            location = selectedRange.length == markedRange.length
                && selectedRange.location != NSNotFound
                ? selectedRange.location : markedRange.location
            clientObject = client as AnyObject
            self.bundleIdentifier = bundleIdentifier
            precedingText = RecentCommit.precedingText(of: location, in: client)
            clickCount = RecentCommit.currentClickCount
        }
    }

    init(text: String, at place: Place, conversion: Conversion, inputRevision: UInt) {
        self.text = text
        range = NSRange(location: place.location, length: text.utf16.count)
        self.conversion = conversion
        self.inputRevision = inputRevision
        clientObject = place.clientObject
        bundleIdentifier = place.bundleIdentifier
        precedingText = place.precedingText
        clickCount = place.clickCount
    }

    /// The same input target with nothing clicked since
    func isSameInput(_ client: any IMKTextInput) -> Bool {
        !SecureInputDetector.isEnabled
            && client as AnyObject === clientObject
            && client.bundleIdentifier() == bundleIdentifier
            && Self.currentClickCount == clickCount
    }

    /// The same input target with the cursor right after the same text,
    /// nothing marked or selected and nothing clicked since. Anything the
    /// application does not tell counts as changed
    func isUnchanged(in client: any IMKTextInput) -> Bool {
        hasText(
            in: client,
            whileSelecting: NSRange(location: NSMaxRange(range), length: 0)
        )
    }

    /// As `isUnchanged`, but with exactly the committed text selected, so
    /// text marked next takes its place
    func isSelected(in client: any IMKTextInput) -> Bool {
        hasText(in: client, whileSelecting: range)
    }

    private func hasText(
        in client: any IMKTextInput,
        whileSelecting selectedRange: NSRange
    ) -> Bool {
        guard isSameInput(client), Self.markedRange(in: client) == nil,
              client.selectedRange() == selectedRange,
              hasText(in: client) else { return false }
        guard let precedingText else { return true }
        return Self.precedingText(of: range.location, in: client)
            .map { Self.isSameText($0, precedingText) } ?? false
    }

    /// The process the input target belongs to, which need not be the
    /// frontmost one, as with a panel shown over another application. Nil
    /// when it cannot be told from others of the same application
    var processIdentifier: pid_t? {
        let applications = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        )
        if applications.count == 1 { return applications[0].processIdentifier }
        return applications.first(where: \.isActive)?.processIdentifier
    }

    /// The document has the committed text in its range
    func hasText(in client: any IMKTextInput) -> Bool {
        hasText(in: client, at: range)
    }

    /// Where the committed text went when it was marked again
    enum Marking {
        /// It is marked where it was committed
        case inPlace
        /// The application marked it again after the committed text, which
        /// is still there: both were read
        case added(NSRange)
        /// Neither can be told, as while the application takes the text
        case unsettled
    }

    /// The marked text and the committed one are the same, so finding the
    /// text in its range does not tell them apart; the marked range has to
    /// agree. One the application still tells from before is unsettled
    func marking(in client: any IMKTextInput, isFollowedBySameText: Bool) -> Marking {
        let markedRange = client.markedRange()
        guard markedRange.length == range.length, hasText(in: client) else {
            return .unsettled
        }
        if markedRange == range { return .inPlace }
        guard !isFollowedBySameText, markedRange == followingRange,
              hasText(in: client, at: followingRange) else { return .unsettled }
        return .added(markedRange)
    }

    /// Read before the text is marked, as a second one then is no sign of
    /// the application having added it
    func isFollowedBySameText(in client: any IMKTextInput) -> Bool {
        hasText(in: client, at: followingRange)
    }

    /// The range the text is put over when marking it did not succeed: one
    /// that reads the same text, so nothing else is replaced, or the empty
    /// one it was lost from. Nil where the document is to be left alone
    func rangeToPutBack(in client: any IMKTextInput) -> NSRange? {
        guard let markedRange = Self.markedRange(in: client) else {
            // Still only selected, as before it was marked
            if client.selectedRange() == range, hasText(in: client) { return range }
            return isRemoved(in: client)
                ? NSRange(location: range.location, length: 0) : nil
        }
        if hasText(in: client, at: markedRange) { return markedRange }
        if hasText(in: client) { return range }
        return markedRange == range && Self.text(in: range, of: client) == nil
            ? range : nil
    }

    /// Nothing is left where the text was: the cursor is at its start,
    /// after the same text as before
    func isRemoved(in client: any IMKTextInput) -> Bool {
        guard client.selectedRange() == NSRange(location: range.location, length: 0),
              !hasText(in: client) else { return false }
        guard range.location > 0 else { return true }
        guard let precedingText else { return false }
        return Self.precedingText(of: range.location, in: client)
            .map { Self.isSameText($0, precedingText) } ?? false
    }

    /// How the document differs from the text marked in its place, for the
    /// log: neither a text nor a position
    func diagnosticState(in client: any IMKTextInput) -> String {
        let marked = switch Self.markedRange(in: client) {
        case nil: "none"
        case range: "inPlace"
        case followingRange: "following"
        case let other? where other.length == range.length: "elsewhere"
        default: "otherLength"
        }
        let selected = switch client.selectedRange() {
        case range: "text"
        case NSRange(location: NSMaxRange(range), length: 0): "end"
        case NSRange(location: range.location, length: 0): "start"
        case let other where other.location == NSNotFound: "none"
        default: "elsewhere"
        }
        return "marked=\(marked) selected=\(selected) text=\(comparison(at: range, in: client)) following=\(comparison(at: followingRange, in: client))"
    }

    private func comparison(at range: NSRange, in client: any IMKTextInput) -> String {
        Self.text(in: range, of: client).map {
            Self.isSameText($0, text) ? "same" : "different"
        } ?? "unreadable"
    }

    /// Nil where nothing is marked
    static func markedRange(in client: any IMKTextInput) -> NSRange? {
        let markedRange = client.markedRange()
        return markedRange.location != NSNotFound && markedRange.length > 0
            ? markedRange : nil
    }

    private var followingRange: NSRange {
        NSRange(location: NSMaxRange(range), length: range.length)
    }

    private func hasText(in client: any IMKTextInput, at range: NSRange) -> Bool {
        Self.text(in: range, of: client)
            .map { Self.isSameText($0, text) } ?? false
    }

    /// Clicks since the login. One can move the cursor to another field
    /// without a word to the input method
    private static var currentClickCount: UInt32 {
        [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(0) {
            $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
        }
    }

    private static func precedingText(
        of location: Int,
        in client: any IMKTextInput
    ) -> String? {
        let length = min(location, precedingLength)
        return text(
            in: NSRange(location: location - length, length: length),
            of: client
        )
    }

    /// Nil unless exactly the range asked for is given
    private static func text(in range: NSRange, of client: any IMKTextInput) -> String? {
        guard range.length > 0,
              let text = client.attributedSubstring(from: range)?.string,
              text.utf16.count == range.length else { return nil }
        return text
    }

    /// By UTF-16 units, as `String` also takes other forms of a character
    /// as the same
    private static func isSameText(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.elementsEqual(rhs.utf16)
    }
}
