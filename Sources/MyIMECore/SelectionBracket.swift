import Foundation

/// A pair of brackets put around the selected text
public struct SelectionBracketPair: Equatable, Sendable {
    public let opening: String
    public let closing: String

    public init(opening: String, closing: String) {
        self.opening = opening
        self.closing = closing
    }

    /// Shown in the candidate panel and kept as the remembered choice
    public var label: String { opening + closing }

    public static let all: [SelectionBracketPair] = [
        .init(opening: "「", closing: "」"),
        // Second, next to the default, as it is used nearly as often
        .init(opening: "【", closing: "】"),
        .init(opening: "『", closing: "』"),
        .init(opening: "（", closing: "）"),
        .init(opening: "(", closing: ")"),
        .init(opening: "［", closing: "］"),
        .init(opening: "[", closing: "]"),
        .init(opening: "｛", closing: "｝"),
        .init(opening: "{", closing: "}"),
        .init(opening: "〈", closing: "〉"),
        .init(opening: "《", closing: "》"),
        .init(opening: "“", closing: "”")
    ]

    public static let standard = all[0]

    public static func pair(labeled label: String) -> SelectionBracketPair? {
        all.first { $0.label == label }
    }

    /// The other bracket of the pair a bracket belongs to, full and half
    /// width kept apart
    public static func partner(of bracket: String) -> String? {
        partners[bracket]
    }

    private static let partners: [String: String] = Dictionary(
        uniqueKeysWithValues: all.flatMap {
            [($0.opening, $0.closing), ($0.closing, $0.opening)]
        }
    )
}

/// Brackets of a pair ranked together: choosing either side ranks both by
/// that choice, so `（` chosen puts `）` first among the brackets where it
/// is offered, and the pair chosen last comes first. Only the order of the
/// candidates offered changes; nothing is added or learned
public enum BracketPairRanking {
    /// `globalRanks` is the history's last choice of each candidate on the
    /// one sequence all choices share; `readingRanks` what the reading
    /// itself learned. A bracket typed as one symbol is always ranked so;
    /// a longer reading, such as `kakko`, only once a bracket was chosen
    /// for it, so a bracket chosen elsewhere does not pass its words
    public static func ranks(
        globalRanks: [String: Int],
        readingRanks: [String: Int],
        reading: String
    ) -> [String: Int] {
        guard reading.count == 1
                || readingRanks.keys.contains(where: {
                    SelectionBracketPair.partner(of: $0) != nil
                }) else { return [:] }
        var result: [String: Int] = [:]
        for pair in SelectionBracketPair.all {
            let rank = max(globalRanks[pair.opening] ?? 0, globalRanks[pair.closing] ?? 0)
            guard rank > 0 else { continue }
            result[pair.opening] = rank
            result[pair.closing] = rank
        }
        return result
    }
}

public enum SelectionBracketWrapper {
    /// `NSTextInputClient` uses this sentinel to replace its current
    /// selection. This lets the client perform the replacement as normal
    /// text input and place the caret after the inserted text
    public static let currentSelectionReplacementRange = NSRange(
        location: NSNotFound,
        length: NSNotFound
    )

    /// Whether a selection is worth wrapping: one of white space alone is
    /// not, which is also what Google Docs gives input methods in place of
    /// the text selected in the document. Docs inserts what replaces it
    /// before the selection, so wrapping it only adds stray brackets there
    public static func canWrap(_ text: String) -> Bool {
        !text.isEmpty && !text.allSatisfy(\.isWhitespace)
    }

    /// The collapsed selection expected after replacing `selectedRange`
    /// with a wrapped string of `wrappedLength` UTF-16 code units
    public static func expectedCaretRange(
        afterReplacing selectedRange: NSRange,
        wrappedLength: Int
    ) -> NSRange {
        NSRange(
            location: selectedRange.location + wrappedLength,
            length: 0
        )
    }

    /// The selection with the brackets around it; each bracket takes the
    /// formatting of the character it sits next to, so styled text keeps
    /// its look where the application accepts attributes
    public static func wrapped(
        _ selection: NSAttributedString,
        in pair: SelectionBracketPair
    ) -> NSAttributedString? {
        guard canWrap(selection.string) else { return nil }
        let result = NSMutableAttributedString(
            string: pair.opening,
            attributes: selection.attributes(at: 0, effectiveRange: nil)
        )
        result.append(selection)
        result.append(NSAttributedString(
            string: pair.closing,
            attributes: selection.attributes(
                at: selection.length - 1,
                effectiveRange: nil
            )
        ))
        return result
    }
}

/// The brackets put around selections, most recently used first, kept
/// across launches. The one bracket kept before the history began starts it
public struct SelectionBracketPreference: @unchecked Sendable {
    /// The bracket chosen last, from before the history
    public static let defaultsKey = "SelectionBracketPair"
    public static let historyKey = "SelectionBracketHistory"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Used brackets, newest first, each once
    public var history: [SelectionBracketPair] {
        if let labels = defaults.stringArray(forKey: Self.historyKey) {
            return labels.compactMap(SelectionBracketPair.pair(labeled:))
        }
        return defaults.string(forKey: Self.defaultsKey)
            .flatMap(SelectionBracketPair.pair(labeled:))
            .map { [$0] } ?? []
    }

    /// Every bracket, the used ones first by how recently, the rest in
    /// their usual order
    public var orderedPairs: [SelectionBracketPair] {
        let used = history
        return used + SelectionBracketPair.all.filter { !used.contains($0) }
    }

    /// The bracket chosen last
    public var pair: SelectionBracketPair {
        history.first ?? .standard
    }

    /// A bracket put around a selection goes to the front
    public func remember(_ pair: SelectionBracketPair) {
        let labels = ([pair] + history.filter { $0 != pair })
            .prefix(SelectionBracketPair.all.count)
            .map(\.label)
        defaults.set(Array(labels), forKey: Self.historyKey)
        defaults.set(pair.label, forKey: Self.defaultsKey)
    }
}

/// What a key does while the brackets are being chosen
public enum SelectionBracketCommand: Equatable, Sendable {
    case previous
    case next
    case apply
    case cancel
}

/// Choosing a bracket for the selection captured when the panel opened;
/// the brackets go in only while the same application still has the same
/// text selected
public struct SelectionBracketChoice: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case moved
        case apply(SelectionBracketPair)
        case cancel
    }

    public let applicationIdentifier: String?
    public let selectedRange: NSRange
    public let selectedText: String
    /// The brackets in the order shown, fixed while the panel is open
    public let pairs: [SelectionBracketPair]
    public private(set) var selectedIndex = 0

    /// Opens on the first of `pairs`, the one used last
    public init(
        applicationIdentifier: String?,
        selectedRange: NSRange,
        selectedText: String,
        pairs: [SelectionBracketPair] = SelectionBracketPair.all
    ) {
        self.applicationIdentifier = applicationIdentifier
        self.selectedRange = selectedRange
        self.selectedText = selectedText
        self.pairs = pairs.isEmpty ? SelectionBracketPair.all : pairs
    }

    public var labels: [String] { pairs.map(\.label) }

    public var selectedPair: SelectionBracketPair {
        pairs[selectedIndex]
    }

    public mutating func handle(_ command: SelectionBracketCommand) -> Outcome {
        switch command {
        case .previous:
            move(by: -1)
            return .moved
        case .next:
            move(by: 1)
            return .moved
        case .apply:
            return .apply(selectedPair)
        case .cancel:
            return .cancel
        }
    }

    /// Moves through the pairs, wrapping at either end
    public mutating func move(by offset: Int) {
        let count = pairs.count
        selectedIndex = ((selectedIndex + offset) % count + count) % count
    }

    public mutating func select(_ index: Int) {
        guard pairs.indices.contains(index) else { return }
        selectedIndex = index
    }

    public func appliesTo(
        applicationIdentifier: String?,
        range: NSRange,
        text: String
    ) -> Bool {
        applicationIdentifier == self.applicationIdentifier
            && range == selectedRange
            && text == selectedText
    }
}

public enum ShortcutConflict {
    /// The first other feature already using the shortcut
    public static func conflictingFeature<Feature: Equatable>(
        for storageValue: String,
        assignedTo feature: Feature,
        among assignments: [(Feature, String)]
    ) -> Feature? {
        assignments.first {
            $0.0 != feature && $0.1 == storageValue
        }?.0
    }
}
