import AppKit
import InputMethodKit
import os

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
        /// Nothing of the preview is in the document, and nothing is shown
        /// for the rest of the selection
        case hidden
        /// What is in the document is not known to be the preview
        case lost
    }

    enum CommitTarget {
        case notShown
        case markedText
        case lost
    }

    private enum State {
        case ready, inline, hidden, lost, ended
    }

    /// Applications that apply marked text in another process report it a
    /// little later; one that has not by then is given up
    private static let confirmationTimeout: TimeInterval = 0.2
    private static let confirmationInterval: UInt32 = 5_000
    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "time"
    )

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

    func show(_ text: String) -> Outcome {
        switch state {
        case .hidden: return .hidden
        case .lost, .ended: return .lost
        case .inline where text == shownText: return .inline
        case .ready, .inline: break
        }
        guard !isUpdating else { return .inline }
        isUpdating = true
        defer { isUpdating = false }
        guard isSameClient else { return lose("client changed") }
        guard !SecureInputDetector.isEnabled else {
            return remove("secure input")
        }

        let replacementRange: NSRange
        if state == .inline {
            guard let range = ownedRange(
                of: issuedTexts,
                atOrigin: true
            ) else { return remove("marked text changed") }
            replacementRange = range
        } else {
            guard isUntouched else { return remove("input position changed") }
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
        guard !withdrawalRequested else { return remove("commit requested") }
        guard isConfirmed else { return remove("not confirmed") }
        shownText = text
        issuedTexts = [text]
        state = .inline
        return .inline
    }

    /// Takes the preview out for the rest of the selection, when the
    /// application asks for its composition to end
    func withdraw() -> Outcome {
        guard !isUpdating else {
            withdrawalRequested = true
            return .inline
        }
        switch state {
        case .hidden: return .hidden
        case .lost, .ended: return .lost
        case .ready, .inline: break
        }
        isUpdating = true
        defer { isUpdating = false }
        return remove("commit requested")
    }

    /// Ends the preview, leaving marked text that is still the preview's own
    /// for the value inserted next to replace
    func endForCommit() -> CommitTarget {
        defer { state = .ended }
        switch state {
        case .ready, .hidden:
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
        // An update in progress takes it out by itself once it returns
        guard !isUpdating else {
            withdrawalRequested = true
            return
        }
        if state == .inline {
            isUpdating = true
            _ = remove("selection ended")
            isUpdating = false
        }
        state = .ended
    }

    // MARK: Document

    private func remove(_ reason: String) -> Outcome {
        guard isSameClient else { return lose(reason) }
        log("hidden", reason: reason)
        guard !issuedTexts.isEmpty else {
            state = .hidden
            return .hidden
        }
        if let range = ownedRange(of: issuedTexts, atOrigin: false) {
            clearMarkedText(replacing: range)
        } else if isUntouched {
            // The application ignored the text or has not applied it yet;
            // with nothing marked or selected this removes nothing else
            clearMarkedText(replacing: Self.unspecifiedRange)
        } else {
            return lose(reason)
        }
        guard waitUntil({ isUntouched }) else { return lose(reason) }
        shownText = nil
        issuedTexts = []
        state = .hidden
        return .hidden
    }

    private func lose(_ reason: String) -> Outcome {
        log("lost", reason: reason)
        state = .lost
        return .lost
    }

    /// Which check stopped the preview and the positions it saw, never the
    /// text
    private func log(_ outcome: String, reason: String) {
        let marked = NSStringFromRange(textClient.markedRange())
        let selected = NSStringFromRange(textClient.selectedRange())
        let lengths = issuedTexts.map(\.utf16.count)
        Self.logger.notice(
            "preview \(outcome, privacy: .public) reason=\(reason, privacy: .public) origin=\(self.origin, privacy: .public) marked=\(marked, privacy: .public) selected=\(selected, privacy: .public) issuedLengths=\(lengths, privacy: .public) app=\(self.bundleIdentifier, privacy: .public)"
        )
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
