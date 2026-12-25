import AppKit
import InputMethodKit

/// The marked text one time selection shows in the input position
///
/// Calling `setMarkedText` says nothing about what the application did with
/// it, so every change is read back, and only text found where the selection
/// began, or that is exactly what was sent, is replaced or removed. Where
/// that cannot be told, the document is left alone
final class TimeInlinePreview {
    enum Outcome {
        /// Shown in the input position
        case inline
        /// Nothing of the preview is in the document; the rail shows it
        case bar
        /// What is in the document is not known to be the preview
        case lost
    }

    enum CommitTarget {
        case notShown
        case markedText
        case lost
    }

    private enum State {
        case ready, inline, bar, lost, ended
    }

    /// Applications that apply marked text in another process report it a
    /// little later; one that has not by then is given up
    private static let confirmationTimeout: TimeInterval = 0.2
    private static let confirmationInterval: UInt32 = 5_000

    let client: Any
    private let textClient: any IMKTextInput
    private let bundleIdentifier: String
    private let origin: Int
    private var state = State.ready
    private var shownText: String?
    /// Every text the marked range may hold: the last one confirmed and the
    /// one sent after it
    private var issuedTexts: [String] = []
    private var isUpdating = false
    private var withdrawalRequested = false

    /// Nil with text selected, with text already marked, or where the
    /// application does not say
    init?(client: Any) {
        guard !SecureInputDetector.isEnabled,
              let textClient = client as? IMKTextInput,
              let bundleIdentifier = textClient.bundleIdentifier() else {
            return nil
        }
        let selectedRange = textClient.selectedRange()
        guard selectedRange.location != NSNotFound,
              selectedRange.length == 0,
              Self.isEmpty(textClient.markedRange()) else { return nil }
        self.client = client
        self.textClient = textClient
        self.bundleIdentifier = bundleIdentifier
        origin = selectedRange.location
    }

    var isInline: Bool { state == .inline }
    var isWaitingToShow: Bool { state == .ready }

    func show(_ text: String) -> Outcome {
        switch state {
        case .bar: return .bar
        case .lost, .ended: return .lost
        case .inline where text == shownText: return .inline
        case .ready, .inline: break
        }
        guard !isUpdating else { return .inline }
        isUpdating = true
        defer { isUpdating = false }
        guard isSameClient else { return lose() }
        guard !SecureInputDetector.isEnabled else { return withdraw() }

        let replacementRange: NSRange
        if state == .inline {
            guard let range = ownedRange(
                of: issuedTexts,
                atOrigin: true
            ) else { return withdraw() }
            replacementRange = range
        } else {
            guard isUntouched else { return withdraw() }
            replacementRange = Self.unspecifiedRange
        }
        issuedTexts = (shownText.map { [$0] } ?? []) + [text]
        textClient.setMarkedText(
            text,
            selectionRange: NSRange(location: text.utf16.count, length: 0),
            replacementRange: replacementRange
        )
        let isConfirmed = waitUntil {
            ownedRange(of: [text], atOrigin: true) != nil
        }
        guard isConfirmed, !withdrawalRequested else { return withdraw() }
        shownText = text
        issuedTexts = [text]
        state = .inline
        return .inline
    }

    /// Takes the preview out for the rest of the selection
    func moveToBar() -> Outcome {
        guard !isUpdating else {
            withdrawalRequested = true
            return .inline
        }
        guard state == .inline else { return state == .bar ? .bar : .lost }
        isUpdating = true
        defer { isUpdating = false }
        return withdraw()
    }

    /// Takes the preview out until the next `show`; false when it could not
    /// be confirmed to be gone
    func suspend() -> Bool {
        switch state {
        case .ready, .bar: return true
        case .lost, .ended: return false
        case .inline: break
        }
        guard case .bar = moveToBar() else { return false }
        state = .ready
        return true
    }

    /// Ends the preview, leaving marked text that is still the preview's own
    /// for the value inserted next to replace
    func endForCommit() -> CommitTarget {
        defer { state = .ended }
        switch state {
        case .ready, .bar:
            return .notShown
        case .lost, .ended:
            return .lost
        case .inline:
            guard isSameClient,
                  ownedRange(of: issuedTexts, atOrigin: true) != nil else {
                return .lost
            }
            return .markedText
        }
    }

    /// Ends the preview and puts the document back as it was
    func end() {
        if state == .inline || isUpdating { _ = moveToBar() }
        // An update in progress withdraws by itself once it returns
        if !isUpdating { state = .ended }
    }

    // MARK: Document

    private func withdraw() -> Outcome {
        guard isSameClient else { return lose() }
        guard !issuedTexts.isEmpty else {
            state = .bar
            return .bar
        }
        if let range = ownedRange(of: issuedTexts, atOrigin: false) {
            clearMarkedText(replacing: range)
        } else if isUntouched {
            // The application ignored the text or has not applied it yet;
            // with nothing marked or selected this removes nothing else
            clearMarkedText(replacing: Self.unspecifiedRange)
        } else {
            return lose()
        }
        guard waitUntil({ isUntouched }) else { return lose() }
        shownText = nil
        issuedTexts = []
        state = .bar
        return .bar
    }

    private func lose() -> Outcome {
        state = .lost
        return .lost
    }

    private func clearMarkedText(replacing range: NSRange) {
        textClient.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: range
        )
    }

    private var isSameClient: Bool {
        textClient.bundleIdentifier() == bundleIdentifier
    }

    /// Nothing marked, and the cursor where the selection of a time began
    private var isUntouched: Bool {
        Self.isEmpty(textClient.markedRange())
            && textClient.selectedRange() == NSRange(location: origin, length: 0)
    }

    /// The marked range when it holds one of `texts`; where the application
    /// does not tell the text, its length is compared. Nothing was marked
    /// before the preview, so an application counting locations another way
    /// (`atOrigin` false) can still have it removed
    private func ownedRange(of texts: [String], atOrigin: Bool) -> NSRange? {
        let range = textClient.markedRange()
        guard !Self.isEmpty(range),
              !atOrigin || range.location == origin,
              texts.contains(where: { $0.utf16.count == range.length }) else {
            return nil
        }
        if let content = textClient.attributedSubstring(from: range)?.string,
           !content.isEmpty,
           !texts.contains(content) {
            return nil
        }
        return range
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime
            + Self.confirmationTimeout
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                return false
            }
            usleep(Self.confirmationInterval)
        }
        return true
    }

    private static let unspecifiedRange = NSRange(
        location: NSNotFound,
        length: NSNotFound
    )

    private static func isEmpty(_ range: NSRange) -> Bool {
        range.location == NSNotFound || range.length == 0
    }
}
