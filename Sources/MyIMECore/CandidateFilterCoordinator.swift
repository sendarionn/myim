import Foundation

/// The items of the filter panel, in the order they are laid out and moved
/// through
public enum CandidateFilterItem: Int, CaseIterable, Sendable {
    case characterCount
    case contains
    case hiragana
    case katakana
    case kanji
    case alphanumeric

    /// The items as they are laid out in the panel
    private static let rows: [[CandidateFilterItem]] = [
        [.characterCount],
        [.contains],
        [.hiragana, .katakana],
        [.kanji, .alphanumeric]
    ]

    /// The condition a character type button turns on; nil for the fields
    public var characterTypeCondition: CandidateFilterCondition? {
        switch self {
        case .characterCount, .contains: nil
        case .kanji: .characterType(.kanji)
        case .hiragana: .characterType(.hiragana)
        case .katakana: .characterType(.katakana)
        case .alphanumeric: .characterType(.alphanumeric)
        }
    }

    public func moved(by offset: Int) -> CandidateFilterItem {
        let count = Self.allCases.count
        return Self.allCases[((rawValue + offset) % count + count) % count]
    }

    /// The item `offset` rows below, in the same column where the row has it
    public func movedAcrossRows(by offset: Int) -> CandidateFilterItem {
        guard let row = Self.rows.firstIndex(where: { $0.contains(self) }),
              let column = Self.rows[row].firstIndex(of: self) else {
            return self
        }
        let count = Self.rows.count
        let target = Self.rows[((row + offset) % count + count) % count]
        return target[min(column, target.count - 1)]
    }

    /// The row of the panel the item is in, from the top
    public var row: Int {
        Self.rows.firstIndex { $0.contains(self) } ?? 0
    }

    /// The item `offset` columns to the right in the same row; nil past the
    /// end of the row
    public func movedWithinRow(by offset: Int) -> CandidateFilterItem? {
        let items = Self.rows[row]
        guard let column = items.firstIndex(of: self),
              items.indices.contains(column + offset) else { return nil }
        return items[column + offset]
    }

    /// The item at the left or the right end of `row`, or of the nearest
    /// row there is
    public static func endItem(
        inRow row: Int,
        onRight: Bool
    ) -> CandidateFilterItem {
        let items = rows[min(max(row, 0), rows.count - 1)]
        return onRight ? items[items.count - 1] : items[0]
    }
}

/// What confirming the text typed in a field did
public struct CandidateFilterConfirmation: Equatable, Sendable {
    public struct Conversion: Equatable, Sendable {
        public let value: String
        public let reading: String
    }

    /// Whether the effective conditions changed, so the candidates have to
    /// be filtered again
    public let conditionsChanged: Bool
    /// The conversion chosen and what it was typed as; nil for text
    /// confirmed as typed
    public let conversion: Conversion?
}

public enum CandidateFilterEscapeAction: Equatable, Sendable {
    case refreshDraftChoices
    case showFilteredCandidates
    case restoreUnfilteredCandidates
    case cancelDraft
}

public struct CandidateFilterDraftPage: Equatable, Sendable {
    public let choices: [String]
    public let selectedIndex: Int?

    public init(
        choices: [String],
        selectedIndex: Int?
    ) {
        self.choices = choices
        self.selectedIndex = selectedIndex
    }
}

public struct CandidateFilterCoordinator: Sendable {
    private static let maximumCharacterCountDigits = 4

    private var session = CandidateFilterInputSession()
    /// The item the keys go to; nil while they go to the candidates
    public private(set) var focusedItem: CandidateFilterItem?
    /// The item the keys return to
    public private(set) var lastFocusedItem = CandidateFilterItem.characterCount
    /// Digits typed but not confirmed; nil while the field shows the
    /// condition
    private var typedCharacterCount: String?

    public init() {}

    // MARK: The fixed items of the panel

    public var characterCountText: String {
        typedCharacterCount ?? confirmedCharacterCountText
    }

    /// The text of the condition with what is being typed after it
    public var containsText: String {
        confirmedContainsText
            + (selectedConversion ?? session.draft?.input ?? "")
    }

    public var selectedCharacterTypes: Set<CandidateFilterItem> {
        Set(CandidateFilterItem.allCases.filter { item in
            item.characterTypeCondition.map {
                session.conditions.contains($0)
            } ?? false
        })
    }

    public var hasUnconfirmedInput: Bool {
        typedCharacterCount != nil || session.draft?.input.isEmpty == false
    }

    /// Whether the text typed has conversions other than itself to choose
    public var hasConversionChoices: Bool {
        guard let draft = session.draft, !draft.input.isEmpty else {
            return false
        }
        return !draft.choices.isEmpty && draft.choices != [draft.input]
    }

    private var selectedConversion: String? {
        guard let draft = session.draft,
              let index = draft.selectedIndex,
              draft.choices.indices.contains(index) else { return nil }
        return draft.choices[index]
    }

    private var confirmedCharacterCountText: String {
        for case let .characterCount(count) in session.conditions {
            return String(count)
        }
        return ""
    }

    private var confirmedContainsText: String {
        for case let .contains(value) in session.conditions {
            return value
        }
        return ""
    }

    /// Text not confirmed in the item left is dropped
    public mutating func focus(_ item: CandidateFilterItem) {
        guard focusedItem != item else { return }
        focusedItem = item
        lastFocusedItem = item
        discardUnconfirmedInput()
    }

    public mutating func endEditing() {
        focusedItem = nil
        discardUnconfirmedInput()
    }

    private mutating func discardUnconfirmedInput() {
        typedCharacterCount = nil
        if focusedItem == .contains {
            session.beginDraft()
        } else {
            session.cancelDraft()
        }
    }

    /// Digits only, never beginning with 0, so the text is always a count
    /// a candidate can have; returns whether the effective conditions
    /// changed
    public mutating func typeCharacterCount(_ value: String) -> Bool {
        let previousConditions = effectiveConditions
        var text = characterCountText
        for character in value where ("0"..."9").contains(character) {
            guard text.count < Self.maximumCharacterCountDigits,
                  !(text.isEmpty && character == "0") else { continue }
            text.append(character)
        }
        typedCharacterCount = text == confirmedCharacterCountText ? nil : text
        return effectiveConditions != previousConditions
    }

    /// Deletes from what is typed, then from the text of the condition;
    /// returns whether the effective conditions changed
    public mutating func deleteBackwardInFocusedItem() -> Bool {
        switch focusedItem {
        case .characterCount:
            let previousConditions = effectiveConditions
            let text = String(characterCountText.dropLast())
            if text.isEmpty {
                typedCharacterCount = nil
                _ = setCharacterCount(nil)
            } else {
                typedCharacterCount = text == confirmedCharacterCountText
                    ? nil
                    : text
            }
            return effectiveConditions != previousConditions
        case .contains:
            if session.deleteBackwardFromDraft() { return false }
            return setContains(String(confirmedContainsText.dropLast()))
        default:
            return false
        }
    }

    /// `choice` is a conversion clicked; without one the conversion
    /// selected, or else the text as typed, is confirmed
    public mutating func confirmInput(
        choosing choice: String? = nil
    ) -> CandidateFilterConfirmation {
        if let typed = typedCharacterCount {
            typedCharacterCount = nil
            _ = setCharacterCount(Int(typed))
            // The candidates are already filtered by the digits typed
            return CandidateFilterConfirmation(
                conditionsChanged: false,
                conversion: nil
            )
        }
        guard let input = session.draft?.input, !input.isEmpty else {
            return CandidateFilterConfirmation(
                conditionsChanged: false,
                conversion: nil
            )
        }
        let chosen = choice ?? selectedConversion
        let value = chosen
            ?? input.trimmingCharacters(in: .whitespacesAndNewlines)
        session.beginDraft()
        return CandidateFilterConfirmation(
            conditionsChanged: setContains(confirmedContainsText + value),
            conversion: chosen.map { .init(value: $0, reading: input) }
        )
    }

    /// Returns whether the conditions changed
    public mutating func toggleCharacterType(
        _ item: CandidateFilterItem
    ) -> Bool {
        guard let condition = item.characterTypeCondition else { return false }
        return session.setCondition(
            session.conditions.contains(condition) ? nil : condition,
            replacing: { $0 == condition }
        )
    }

    /// Text being typed is dropped first; after that the condition added
    /// last goes
    public mutating func cancelInputOrRemoveLastCondition(
        hasUnfilteredCandidates: Bool
    ) -> CandidateFilterEscapeAction {
        if hasUnconfirmedInput {
            let previousConditions = effectiveConditions
            discardUnconfirmedInput()
            // Even with no condition left the panel stays open
            return effectiveConditions == previousConditions
                ? .refreshDraftChoices
                : .showFilteredCandidates
        }
        let action = removeLastCondition(
            hasUnfilteredCandidates: hasUnfilteredCandidates
        )
        discardUnconfirmedInput()
        return action
    }

    private mutating func setCharacterCount(_ count: Int?) -> Bool {
        Self.setCharacterCount(count, in: &session)
    }

    private static func setCharacterCount(
        _ count: Int?,
        in session: inout CandidateFilterInputSession
    ) -> Bool {
        session.setCondition(count.map { .characterCount($0) }) {
            if case .characterCount = $0 { return true }
            return false
        }
    }

    private mutating func setContains(_ value: String) -> Bool {
        session.setCondition(value.isEmpty ? nil : .contains(value)) {
            if case .contains = $0 { return true }
            return false
        }
    }

    // MARK: The text being typed and the conditions

    public var draft: CandidateFilterDraft? {
        session.draft
    }

    /// The confirmed conditions, in the order they were added
    public var conditions: [CandidateFilterCondition] {
        session.conditions
    }

    /// The conditions the candidates are filtered by: the confirmed ones,
    /// with the digits being typed as the character count
    public var effectiveConditions: [CandidateFilterCondition] {
        guard let count = typedCharacterCount.flatMap({ Int($0) }) else {
            return session.conditions
        }
        var edited = session
        _ = Self.setCharacterCount(count, in: &edited)
        return edited.conditions
    }

    public mutating func appendToDraft(_ value: String) {
        session.appendToDraft(value)
    }

    @discardableResult
    public mutating func moveDraftSelection(by offset: Int) -> Bool {
        session.moveDraftSelection(by: offset)
    }

    /// The first of the variants is the input itself, a choice only when
    /// there is no other
    public mutating func refreshChoices(
        queryVariants: (String) -> [String]
    ) {
        guard let draft = session.draft else { return }
        var choices: [String] = []
        if !draft.input.isEmpty {
            let variants = queryVariants(draft.input)
            let conversionCandidates = variants.count > 1
                ? variants.dropFirst()
                : variants[...]
            var seen = Set<String>()
            for convertedInput in conversionCandidates
            where seen.insert(convertedInput).inserted {
                choices.append(convertedInput)
            }
        }
        session.updateDraftChoices(choices)
    }

    public mutating func removeLastCondition(
        hasUnfilteredCandidates: Bool
    ) -> CandidateFilterEscapeAction {
        guard hasUnfilteredCandidates else {
            session.cancelDraft()
            return .cancelDraft
        }
        _ = session.removeLastCondition()
        return session.conditions.isEmpty
            ? .restoreUnfilteredCandidates
            : .showFilteredCandidates
    }

    public func visibleDraftPage(
        maximumCount: Int
    ) -> CandidateFilterDraftPage? {
        guard let draft = session.draft, maximumCount > 0 else { return nil }
        let selectedIndex = draft.selectedIndex ?? 0
        let pageStart = selectedIndex / maximumCount * maximumCount
        let pageEnd = min(pageStart + maximumCount, draft.choices.count)
        let choices = pageStart < pageEnd
            ? Array(draft.choices[pageStart..<pageEnd])
            : []
        return CandidateFilterDraftPage(
            choices: choices,
            selectedIndex: draft.selectedIndex.map { $0 - pageStart }
        )
    }

    public func filteredCandidates(
        _ candidates: [String],
        using filter: CandidateFilter
    ) -> [String] {
        filter.filtered(candidates, conditions: effectiveConditions)
    }

    public mutating func reset() {
        focusedItem = nil
        lastFocusedItem = .characterCount
        typedCharacterCount = nil
        session.reset()
    }
}
