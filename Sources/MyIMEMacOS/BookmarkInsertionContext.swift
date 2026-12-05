import AppKit
import InputMethodKit
import MyIMECore

final class BookmarkInsertionContext {
    private weak var clientObject: AnyObject?
    let selectedRange: NSRange
    /// The text selected when the search began, which the URL replaces;
    /// nil with nothing selected or where the application does not say
    let selectedText: String?
    let bundleIdentifier: String
    let anchorFrame: NSRect

    /// The search began on selected text: the document is left untouched
    /// until the URL replaces it
    var replacesSelection: Bool { selectedRange.length > 0 }

    init?(client: Any, anchorFrame: NSRect) {
        guard let object = client as AnyObject?,
              let textClient = client as? IMKTextInput else { return nil }
        let selectedRange = textClient.selectedRange()
        let markedRange = textClient.markedRange()
        guard selectedRange.location != NSNotFound,
              markedRange.location == NSNotFound || markedRange.length == 0,
              let bundleIdentifier = textClient.bundleIdentifier() else {
            return nil
        }
        clientObject = object
        self.selectedRange = selectedRange
        selectedText = selectedRange.length > 0
            ? textClient.attributedSubstring(from: selectedRange)?.string
            : nil
        self.bundleIdentifier = bundleIdentifier
        self.anchorFrame = anchorFrame
    }

    /// The same input target, with the cursor where the search began; the
    /// search text may be shown there as marked text
    func matches(_ client: Any) -> Bool {
        guard let object = client as AnyObject?,
              object === clientObject,
              let textClient = client as? IMKTextInput,
              textClient.bundleIdentifier() == bundleIdentifier else {
            return false
        }
        let markedRange = textClient.markedRange()
        if markedRange.location != NSNotFound, markedRange.length > 0 {
            return markedRange.location == selectedRange.location
        }
        return textClient.selectedRange() == selectedRange
    }

    /// The same target with the same text still selected, as the URL is to
    /// replace; where the application does not tell the text, the range
    /// alone is compared
    func stillSelects(_ client: Any) -> Bool {
        guard replacesSelection, matches(client) else { return false }
        guard let selectedText,
              let textClient = client as? IMKTextInput,
              let current = textClient.attributedSubstring(from: selectedRange)?.string
        else { return true }
        return current == selectedText
    }
}
