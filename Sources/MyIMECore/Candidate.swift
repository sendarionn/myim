public enum CandidateSourceKind: String, CaseIterable, Sendable {
    case unspecified
    case automaticKana
    case userDictionary
    case importedDictionary
    case selectionHistory
    case dateTime
    case numericPrefix
    case javaScriptExtension
    case symbolDictionary
    case basicDictionary
    case systemDictionary
    case verbInflection
    case adjectiveInflection
    case particleComposition
    case englishCompletion
    /// English words for the Japanese reading, from the bundled dictionary
    case japaneseEnglishDictionary
    case uppercase
    case translation
    case fuzzyCandidate
    case nextInput
    case specialConversion
    /// An emoji found by the emoji search for the typed input
    case emoji
}

public struct CandidateOrigin: Equatable, Sendable {
    public struct Attributes: OptionSet, Equatable, Sendable {
        public let rawValue: UInt8

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        public static let generated = Self(rawValue: 1 << 0)
        public static let preservesLongVowelNotation = Self(rawValue: 1 << 1)
        public static let replacesWholeConversionUnit = Self(rawValue: 1 << 2)
    }

    public let source: CandidateSourceKind
    public let reading: String?
    public let isLearnable: Bool
    public let attributes: Attributes
    public let inflectionBase: InflectionBaseIdentity?
    /// Words the candidate is made from other than an inflection's base,
    /// as 私 of the composition 私は
    public let baseWords: [CandidateBaseWord]
    /// The language the candidate is in, where its source says, as for a
    /// translation
    public let languageIdentifier: String?

    public init(
        source: CandidateSourceKind,
        reading: String? = nil,
        isLearnable: Bool = false,
        attributes: Attributes = [],
        inflectionBase: InflectionBaseIdentity? = nil,
        baseWords: [CandidateBaseWord] = [],
        languageIdentifier: String? = nil
    ) {
        self.source = source
        self.reading = reading
        self.isLearnable = isLearnable
        self.attributes = attributes
        self.inflectionBase = inflectionBase
        self.baseWords = baseWords
        self.languageIdentifier = languageIdentifier
    }
}

public struct Candidate: Equatable, Sendable {
    public static let dynamicPreferenceIDMetadataKey = "dynamicPreferenceID"
    /// The corrected reading of a candidate made from an English typo
    /// correction, learned in place of the misspelled input
    public static let correctedReadingMetadataKey = "correctedReading"

    public let storageText: String
    public private(set) var origins: [CandidateOrigin]
    public let priority: Int?
    public let contextualMetadata: [String: String]
    /// The text a reconversion began from, listed first in it
    public private(set) var isReconversionOriginal = false
    /// Shown and committed as it is, without the changes a dictionary
    /// value takes, such as leaving out 〜
    private let keepsText: Bool

    /// The text a reconversion began from where no candidate commits it. No
    /// source made it, so it has no reading and nothing is learned of it
    public init(keepingReconversionOriginal text: String) {
        storageText = text
        origins = []
        priority = nil
        contextualMetadata = [:]
        isReconversionOriginal = true
        keepsText = true
    }

    public init(
        storageText: String,
        source: CandidateSourceKind = .unspecified,
        reading: String? = nil,
        isLearnable: Bool = false,
        attributes: CandidateOrigin.Attributes = [],
        inflectionBase: InflectionBaseIdentity? = nil,
        baseWords: [CandidateBaseWord] = [],
        languageIdentifier: String? = nil,
        priority: Int? = nil,
        contextualMetadata: [String: String] = [:]
    ) {
        self.storageText = storageText
        origins = [CandidateOrigin(
            source: source,
            reading: reading,
            isLearnable: isLearnable,
            attributes: attributes,
            inflectionBase: inflectionBase,
            baseWords: baseWords,
            languageIdentifier: languageIdentifier
        )]
        self.priority = priority
        self.contextualMetadata = contextualMetadata
        keepsText = false
    }

    public var displayText: String {
        keepsText
            ? storageText
            : DictionaryCandidateRepresentation.display(from: storageText)
    }

    public var commitText: String {
        keepsText
            ? storageText
            : DictionaryCandidateRepresentation.value(from: storageText)
    }

    public func commitText(appendingConversionSuffix suffix: String) -> String {
        if keepsText || hasAttribute(.replacesWholeConversionUnit) {
            return commitText
        }
        return commitText + suffix
    }

    /// Kept only for the reconversion, as nothing generated it
    public var isKeptReconversionOriginal: Bool {
        isReconversionOriginal && origins.isEmpty
    }

    /// The candidates of a reconversion with the text it began from first:
    /// the candidate shown and committed as exactly that text, with what is
    /// known of it, or one kept for it. The others stay in their order
    public static func listing(
        reconversionOriginal text: String,
        firstIn candidates: [Candidate],
        conversionSuffix: String = ""
    ) -> [Candidate] {
        var result = candidates
        let index = candidates.firstIndex {
            // By UTF-16 units, as `String` also takes other forms of a
            // character as the same
            !$0.hasDistinctCommitText
                && $0.commitText(appendingConversionSuffix: conversionSuffix)
                    .utf16.elementsEqual(text.utf16)
        }
        var original = index.map { result.remove(at: $0) }
            ?? Candidate(keepingReconversionOriginal: text)
        original.isReconversionOriginal = true
        result.insert(original, at: 0)
        return result
    }

    public var hasDistinctCommitText: Bool {
        displayText != commitText
    }

    public var primarySource: CandidateSourceKind {
        origins.first?.source ?? .unspecified
    }

    public var sources: Set<CandidateSourceKind> {
        Set(origins.map(\.source))
    }

    public var isLearnable: Bool {
        origins.contains(where: \.isLearnable)
    }

    /// Dynamic date/time values are regenerated for the current clock and
    /// must not become historical candidates on their own
    public var allowsSelectionHistory: Bool {
        origins.contains { $0.source != .dateTime }
    }

    public var dynamicPreferenceID: String? {
        contextualMetadata[Self.dynamicPreferenceIDMetadataKey]
    }

    public var correctedReading: String? {
        contextualMetadata[Self.correctedReadingMetadataKey]
    }

    public var selectionHistoryValue: String? {
        allowsSelectionHistory ? storageText : dynamicPreferenceID
    }

    /// The language a source of the candidate says it is in
    public var languageIdentifier: String? {
        origins.lazy.compactMap(\.languageIdentifier).first
    }

    public var uniqueInflectionBase: InflectionBaseIdentity? {
        let bases = Set(origins.compactMap(\.inflectionBase))
        return bases.count == 1 ? bases.first : nil
    }

    public func hasSource(_ source: CandidateSourceKind) -> Bool {
        origins.contains { $0.source == source }
    }

    public func hasAttribute(
        _ attribute: CandidateOrigin.Attributes
    ) -> Bool {
        origins.contains { $0.attributes.contains(attribute) }
    }

    public func mergingOrigins(from other: Candidate) -> Candidate {
        guard storageText == other.storageText else { return self }
        var result = self
        for origin in other.origins where !result.origins.contains(origin) {
            result.origins.append(origin)
        }
        return result
    }
}
