import Foundation

/// Which way a candidate is translated: from the user's first language
/// into the configured languages, and from any other language into the
/// first language
public struct TranslationDirection: Equatable, Sendable {
    public let sourceIdentifier: String
    public let targetIdentifiers: [String]

    public init(sourceIdentifier: String, targetIdentifiers: [String]) {
        self.sourceIdentifier = sourceIdentifier
        self.targetIdentifiers = targetIdentifiers
    }

    /// Nil when the candidate's language is not known well enough, or
    /// there is nothing to translate it into
    public static func resolve(
        sourceIdentifier: String?,
        firstLanguageIdentifier: String,
        configuredTargets: [String]
    ) -> TranslationDirection? {
        guard let sourceIdentifier else { return nil }
        let targets = sourceIdentifier == firstLanguageIdentifier
            ? configuredTargets.filter { $0 != sourceIdentifier }
            : [firstLanguageIdentifier]
        guard !targets.isEmpty else { return nil }
        return TranslationDirection(sourceIdentifier: sourceIdentifier, targetIdentifiers: targets)
    }

    /// The first language of `preferredLanguages`, as ja for ja-JP
    public static func firstLanguageIdentifier(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        guard let first = preferredLanguages.first else { return "ja" }
        return Locale.Language(identifier: first).languageCode?.identifier ?? first
    }
}

/// The language of a candidate, guessed only where it can be told: Japanese
/// by its kana and kanji, English for a candidate made as English, and
/// otherwise a word that is not romaji, by a dictionary of English words
/// or a confident recognizer. A word of letters alone is not taken for
/// English, so romaji typed for Japanese is not translated
public enum CandidateLanguage {
    public static let minimumConfidence = 0.6

    public static func identifier(
        for text: String,
        sources: Set<CandidateSourceKind> = [],
        isEnglishWord: (String) -> Bool,
        recognize: (String) -> (identifier: String, confidence: Double)?
    ) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.contains(where: CharacterSet.letters.contains) else {
            return nil
        }
        if trimmed.unicodeScalars.contains(where: isJapanese) {
            return "ja"
        }
        if !sources.isDisjoint(with: [.englishCompletion, .japaneseEnglishDictionary]) {
            return "en"
        }
        // Letters that read as romaji may be Japanese typed as it is
        if RomajiConverter().hiragana(from: trimmed.lowercased().filter { !$0.isWhitespace }) != nil {
            return nil
        }
        if isEnglishWord(trimmed) {
            return "en"
        }
        guard let recognized = recognize(trimmed),
              recognized.confidence >= minimumConfidence else { return nil }
        return recognized.identifier
    }

    private static func isJapanese(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            true
        default:
            false
        }
    }
}
