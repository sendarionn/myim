import AppKit
import InputMethodKit

/// The input target of one time input and where in it the format goes
///
/// Nothing is put in the document while a time is chosen, so the format goes
/// in only where the cursor or the selection is still what it was at the
/// start, with nothing marked by then
final class TimeInsertionTarget {
    let client: Any
    private let textClient: any IMKTextInput
    private let bundleIdentifier: String
    private let selectedRange: NSRange
    private let selectedText: String?

    /// Nil where the target cannot be told or already has marked text
    init?(client: Any) {
        guard !SecureInputDetector.isEnabled,
              let textClient = client as? IMKTextInput,
              let bundleIdentifier = textClient.bundleIdentifier(),
              Self.hasNoMarkedText(textClient) else { return nil }
        self.client = client
        self.textClient = textClient
        self.bundleIdentifier = bundleIdentifier
        selectedRange = textClient.selectedRange()
        selectedText = Self.text(in: selectedRange, of: textClient)
    }

    /// Whether the format can go in without replacing anything but what was
    /// selected when the time input opened
    var isUnchanged: Bool {
        !SecureInputDetector.isEnabled
            && textClient.bundleIdentifier() == bundleIdentifier
            && Self.hasNoMarkedText(textClient)
            && textClient.selectedRange() == selectedRange
            && Self.text(in: selectedRange, of: textClient) == selectedText
    }

    private static func hasNoMarkedText(_ client: any IMKTextInput) -> Bool {
        let range = client.markedRange()
        return range.location == NSNotFound || range.length == 0
    }

    private static func text(in range: NSRange, of client: any IMKTextInput) -> String? {
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        return client.attributedSubstring(from: range)?.string
    }
}
