import Foundation

public struct KanjiFilterAttributes: Equatable, Sendable {
    public let radical: Character?
    public let components: Set<Character>

    public init(
        radical: Character? = nil,
        components: Set<Character> = []
    ) {
        self.radical = radical
        self.components = components
    }
}

public struct KanjiFilterDatabase: Sendable {
    private let values: [Character: KanjiFilterAttributes]

    public init(values: [Character: KanjiFilterAttributes] = [:]) {
        self.values = values
    }

    /// Each line has the kanji, its radical, its stroke count (not used) and
    /// its components
    public init(text: String) {
        var values: [Character: KanjiFilterAttributes] = [:]
        for line in text.split(whereSeparator: \Character.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4, let kanji = fields[0].first else { continue }
            values[kanji] = KanjiFilterAttributes(
                radical: fields[1].first,
                components: Set(fields[3])
            )
        }
        self.values = values
    }

    public init(text: String, supplementalIDSTexts: [String]) {
        var base = KanjiFilterDatabase(text: text).values
        let supplemental = KanjiIDSComponentParser.components(
            from: supplementalIDSTexts
        )
        for (character, components) in supplemental {
            let current = base[character] ?? KanjiFilterAttributes()
            base[character] = KanjiFilterAttributes(
                radical: current.radical,
                components: current.components.union(components)
            )
        }
        values = base
    }

    public func attributes(for character: Character) -> KanjiFilterAttributes? {
        values[character]
    }
}

public enum KanjiIDSComponentParser {
    public static func components(from texts: [String]) -> [Character: Set<Character>] {
        var direct: [Character: Set<Character>] = [:]
        for text in texts {
            for rawLine in text.split(whereSeparator: \Character.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                let fields = line.split(
                    omittingEmptySubsequences: true,
                    whereSeparator: { $0 == "\t" || $0 == " " }
                )
                guard fields.count >= 3,
                      fields[0].hasPrefix("U+"),
                      let target = fields[1].first else { continue }
                let description = fields.dropFirst(2).joined(separator: " ")
                    .replacingOccurrences(
                        of: #"&[^;]+;|\[[^\]]+\]"#,
                        with: "",
                        options: .regularExpression
                    )
                let values = Set(description.filter {
                    $0 != target && isComponentCharacter($0)
                })
                if !values.isEmpty {
                    direct[target, default: []].formUnion(values)
                }
            }
        }

        var expanded: [Character: Set<Character>] = [:]
        func resolve(_ character: Character, visiting: Set<Character>) -> Set<Character> {
            if let cached = expanded[character] { return cached }
            guard !visiting.contains(character) else { return [] }
            var nextVisiting = visiting
            nextVisiting.insert(character)
            var result = direct[character] ?? []
            for component in Array(result) {
                result.formUnion(resolve(component, visiting: nextVisiting))
            }
            result.remove(character)
            expanded[character] = result
            return result
        }
        for character in direct.keys {
            _ = resolve(character, visiting: [])
        }
        return expanded
    }

    private static func isComponentCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            if (0x2ff0...0x2fff).contains(value) || value == 0x303e {
                return false
            }
            return (0x2e80...0x2fdf).contains(value)
                || (0x31c0...0x31ef).contains(value)
                || (0x3400...0x4dbf).contains(value)
                || (0x4e00...0x9fff).contains(value)
                || (0xf900...0xfaff).contains(value)
                || (0x20000...0x323af).contains(value)
        }
    }
}

public enum KanjiRadicalNormalizer {
    private static let canonicalByVariant: [Character: Character] = [
        "亻": "人",
        "氵": "水",
        "氺": "水",
        "扌": "手",
        "忄": "心",
        "㣺": "心",
        "灬": "火",
        "艹": "艸",
        "礻": "示",
        "衤": "衣",
        "犭": "犬",
        "刂": "刀",
        "攵": "攴",
        "辶": "辵",
        "飠": "食"
    ]

    public static func canonical(_ radical: Character) -> Character {
        canonicalByVariant[radical] ?? radical
    }
}

public enum CandidateFilterArrowNavigation {
    public static func offset(forKeyCode keyCode: Int) -> Int? {
        switch keyCode {
        case 124, 125: 1
        case 123, 126: -1
        default: nil
        }
    }

    public static func offset(forCommand command: String) -> Int? {
        switch command {
        case "moveRight:", "moveDown:": 1
        case "moveLeft:", "moveUp:": -1
        default: nil
        }
    }

    public static func isHorizontal(keyCode: Int) -> Bool {
        [123, 124].contains(keyCode)
    }

    public static func isHorizontal(command: String) -> Bool {
        ["moveLeft:", "moveRight:"].contains(command)
    }
}

public enum CandidateFilterLearning {
    public static func reading(for filterInput: String) -> String? {
        let reading = filterInput.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return reading.isEmpty ? nil : reading
    }
}

public struct CandidateFilterPanelRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct CandidateFilterPanelPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum CandidateFilterPanelPlacement {
    public static func origin(
        beside anchor: CandidateFilterPanelRect,
        panelWidth: Double,
        panelHeight: Double,
        visibleFrame: CandidateFilterPanelRect,
        spacing: Double = 8
    ) -> CandidateFilterPanelPoint {
        let anchorMaxX = anchor.x + anchor.width
        let anchorMaxY = anchor.y + anchor.height
        let visibleMaxX = visibleFrame.x + visibleFrame.width
        let visibleMaxY = visibleFrame.y + visibleFrame.height
        let rightX = anchorMaxX + spacing
        let leftX = anchor.x - spacing - panelWidth
        let x = rightX + panelWidth <= visibleMaxX
            ? rightX
            : max(leftX, visibleFrame.x)
        let alignedY = anchorMaxY - panelHeight
        let y = min(
            max(alignedY, visibleFrame.y),
            visibleMaxY - panelHeight
        )
        return CandidateFilterPanelPoint(x: x, y: y)
    }
}

public enum HorizontalPanelGroupPlacement {
    public static func offset(
        groupMinX: Double,
        groupMaxX: Double,
        visibleMinX: Double,
        visibleMaxX: Double,
        reservedLeftWidth: Double = 0,
        reservedRightWidth: Double = 0
    ) -> Double {
        let reservedGroupMinX = groupMinX - max(reservedLeftWidth, 0)
        let reservedGroupMaxX = groupMaxX + max(reservedRightWidth, 0)
        let groupWidth = reservedGroupMaxX - reservedGroupMinX
        let visibleWidth = visibleMaxX - visibleMinX
        guard groupWidth <= visibleWidth else {
            return visibleMinX - reservedGroupMinX
        }
        if reservedGroupMinX < visibleMinX {
            return visibleMinX - reservedGroupMinX
        }
        if reservedGroupMaxX > visibleMaxX {
            return visibleMaxX - reservedGroupMaxX
        }
        return 0
    }

    /// Number of panels, nearest first, that fit beside a group of
    /// `groupWidth`; at least one is kept so a narrow screen still shows
    /// the nearest panel
    public static func fittingPanelCount(
        panelWidths: [Double],
        spacing: Double,
        groupWidth: Double,
        visibleWidth: Double
    ) -> Int {
        var width = groupWidth
        var count = 0
        for panelWidth in panelWidths {
            width += spacing + panelWidth
            guard width <= visibleWidth else { break }
            count += 1
        }
        return panelWidths.isEmpty ? 0 : max(count, 1)
    }

    /// Space kept beside the group before `panelCount` panels of at most
    /// `panelWidth` appear, so their arrival does not move the group;
    /// it never exceeds what the screen can give
    public static func reservedWidth(
        panelCount: Int,
        panelWidth: Double,
        spacing: Double,
        groupWidth: Double,
        visibleWidth: Double
    ) -> Double {
        let requested = Double(max(panelCount, 0)) * (panelWidth + spacing)
        return min(requested, max(visibleWidth - groupWidth, 0))
    }
}

public enum CandidateFilterCondition: Equatable, Sendable {
    case characterCount(Int)
    case contains(String)
    /// At least one character of the type
    case characterType(CandidateFilterCharacterType)
}

public enum CandidateFilterCharacterType: Equatable, Sendable {
    case hiragana
    case katakana
    case kanji
    case alphanumeric
}

public struct CandidateFilterDraft: Equatable, Sendable {
    public private(set) var input = ""
    /// The conversions of the input
    public private(set) var choices: [String] = []
    public private(set) var selectedIndex: Int?

    public init() {}

    mutating func append(_ value: String) {
        input.append(contentsOf: value)
        selectedIndex = nil
    }

    @discardableResult
    mutating func deleteBackward() -> Bool {
        guard !input.isEmpty else { return false }
        input.removeLast()
        selectedIndex = nil
        return true
    }

    mutating func replaceChoices(_ choices: [String]) {
        self.choices = choices
        if let selectedIndex, !choices.indices.contains(selectedIndex) {
            self.selectedIndex = nil
        }
    }

    @discardableResult
    mutating func moveSelection(by offset: Int) -> Bool {
        guard !choices.isEmpty else { return false }
        let initialIndex = offset > 0 ? -1 : 0
        selectedIndex = (
            (selectedIndex ?? initialIndex) + offset + choices.count
        ) % choices.count
        return true
    }
}

public struct CandidateFilterInputSession: Equatable, Sendable {
    public private(set) var conditions: [CandidateFilterCondition] = []
    public private(set) var draft: CandidateFilterDraft?

    public init() {}

    public mutating func beginDraft() {
        draft = CandidateFilterDraft()
    }

    public mutating func appendToDraft(_ value: String) {
        draft?.append(value)
    }

    @discardableResult
    public mutating func deleteBackwardFromDraft() -> Bool {
        draft?.deleteBackward() ?? false
    }

    public mutating func updateDraftChoices(_ choices: [String]) {
        draft?.replaceChoices(choices)
    }

    @discardableResult
    public mutating func moveDraftSelection(by offset: Int) -> Bool {
        draft?.moveSelection(by: offset) ?? false
    }

    public mutating func cancelDraft() {
        draft = nil
    }

    /// Replaces the condition `isReplaced` finds in its place, adds one
    /// after the others when none is there, or removes it for nil; returns
    /// whether the conditions changed
    public mutating func setCondition(
        _ condition: CandidateFilterCondition?,
        replacing isReplaced: (CandidateFilterCondition) -> Bool
    ) -> Bool {
        guard let index = conditions.firstIndex(where: isReplaced) else {
            guard let condition else { return false }
            conditions.append(condition)
            return true
        }
        guard conditions[index] != condition else { return false }
        if let condition {
            conditions[index] = condition
        } else {
            conditions.remove(at: index)
        }
        return true
    }

    @discardableResult
    public mutating func removeLastCondition() -> Bool {
        draft = nil
        guard !conditions.isEmpty else { return false }
        conditions.removeLast()
        return true
    }

    public mutating func reset() {
        conditions = []
        draft = nil
    }
}

public struct CandidateFilterChoiceGenerator: Sendable {
    private let aliases: [String: [Character]]

    public init(aliasDictionaryText: String = "") {
        aliases = (try? DictionaryParser().parse(aliasDictionaryText)).map {
            Dictionary(uniqueKeysWithValues: $0.map { entry in
                (entry.input, entry.candidates.compactMap(\.first))
            })
        } ?? [:]
    }

    /// The components a reading names, as 氵 for さんずい
    public func components(for input: String) -> [String] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return (aliases[query.lowercased()] ?? []).map { String($0) }
    }
}

public struct CandidateFilter: Sendable {
    private let kanjiDatabase: KanjiFilterDatabase

    public init(kanjiDatabase: KanjiFilterDatabase = KanjiFilterDatabase()) {
        self.kanjiDatabase = kanjiDatabase
    }

    /// The candidates that meet all the conditions, in their order; of the
    /// character types any one is enough
    public func filtered(
        _ candidates: [String],
        conditions: [CandidateFilterCondition]
    ) -> [String] {
        var characterCounts: [Int] = []
        var containedValues: [String] = []
        var characterTypes: [CandidateFilterCharacterType] = []
        for condition in conditions {
            switch condition {
            case let .characterCount(count): characterCounts.append(count)
            case let .contains(value): containedValues.append(value)
            case let .characterType(type): characterTypes.append(type)
            }
        }
        return candidates.filter { candidate in
            characterCounts.allSatisfy { candidate.count == $0 }
                && containedValues.allSatisfy {
                    matchesContains($0, candidate: candidate)
                }
                && (characterTypes.isEmpty || characterTypes.contains {
                    hasCharacter(of: $0, in: candidate)
                })
        }
    }

    private func hasCharacter(
        of type: CandidateFilterCharacterType,
        in candidate: String
    ) -> Bool {
        switch type {
        case .hiragana: candidate.contains(where: isHiragana)
        case .katakana: candidate.contains(where: isKatakana)
        case .kanji: candidate.contains(where: isKanji)
        case .alphanumeric: candidate.contains { $0.isASCII && $0.isLetter || $0.isNumber }
        }
    }

    private func matchesContains(_ value: String, candidate: String) -> Bool {
        if candidate.localizedCaseInsensitiveContains(value) {
            return true
        }
        guard value.count == 1, let element = value.first else {
            return false
        }
        return candidate.contains { character in
            containsCharacterElement(element, in: character)
        }
    }

    private func containsCharacterElement(
        _ element: Character,
        in character: Character
    ) -> Bool {
        let canonicalElement = KanjiRadicalNormalizer.canonical(element)
        if KanjiRadicalNormalizer.canonical(character) == canonicalElement {
            return true
        }
        guard let attributes = kanjiDatabase.attributes(for: character) else {
            return false
        }
        if let radical = attributes.radical,
           KanjiRadicalNormalizer.canonical(radical) == canonicalElement {
            return true
        }
        return attributes.components.contains {
            KanjiRadicalNormalizer.canonical($0) == canonicalElement
        }
    }

    private func isKanji(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy {
            (0x3400...0x4dbf).contains($0.value)
                || (0x4e00...0x9fff).contains($0.value)
                || (0xf900...0xfaff).contains($0.value)
        }
    }

    private func isHiragana(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3040...0x309f).contains($0.value) }
    }

    private func isKatakana(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy {
            (0x30a0...0x30ff).contains($0.value)
                || (0xff65...0xff9f).contains($0.value)
        }
    }
}
