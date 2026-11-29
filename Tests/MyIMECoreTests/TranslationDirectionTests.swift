import Foundation
import Testing
@testable import MyIMECore

@Suite
struct TranslationDirectionTests {
    private let english: Set<String> = ["apple", "read", "kanji"]

    private func language(
        _ text: String,
        sources: Set<CandidateSourceKind> = [],
        recognized: (String, Double)? = nil
    ) -> String? {
        CandidateLanguage.identifier(
            for: text,
            sources: sources,
            isEnglishWord: { english.contains($0) },
            recognize: { _ in recognized.map { (identifier: $0.0, confidence: $0.1) } }
        )
    }

    /// Kana are Japanese, and kanji the Japanese dictionaries gave; other
    /// kanji, as Chinese may be, are told by the recognizer or not at all
    @Test
    func japaneseIsToldByItsKanaAndKanji() {
        #expect(language("りんご") == "ja")
        #expect(language("林檎", sources: [.systemDictionary]) == "ja")
        #expect(language("苹果", recognized: ("zh-Hans", 0.9)) == "zh")
        #expect(language("苹果", recognized: ("zh-Hans", 0.3)) == nil)
    }

    /// The language a candidate's source gives comes first, as for a
    /// translation into Chinese
    @Test
    func aLanguageTheSourceGivesComesFirst() {
        #expect(CandidateLanguage.identifier(
            for: "苹果",
            sources: [.translation],
            languageIdentifier: "zh-Hans",
            isEnglishWord: { _ in false },
            recognize: { _ in nil }
        ) == "zh")
    }

    /// A candidate made as English is English; a word of letters is
    /// English only when it is not romaji and is spelled as English
    @Test
    func englishNeedsMoreThanLetters() {
        #expect(language("apple") == "en")
        #expect(language("ringo", sources: [.englishCompletion]) == "en")
        #expect(language("chopsticks", sources: [.japaneseEnglishDictionary]) == "en")
        // Romaji, even an English word, is left untranslated
        #expect(language("kanji") == nil)
        #expect(language("kyou", recognized: ("en", 0.9)) == nil)
    }

    /// Another language only when the recognizer is sure of it
    @Test
    func otherLanguagesNeedAConfidentRecognizer() {
        #expect(language("bonjour", recognized: ("fr", 0.63)) == "fr")
        #expect(language("bonjour", recognized: ("fr", 0.4)) == nil)
        #expect(language("3.14") == nil)
    }

    /// The first language goes into the configured languages; any other
    /// into the first language
    @Test
    func theDirectionFollowsTheFirstLanguage() {
        #expect(TranslationDirection.resolve(
            sourceIdentifier: "ja", firstLanguageIdentifier: "ja", configuredTargets: ["en", "ko"]
        ) == .init(sourceIdentifier: "ja", targetIdentifiers: ["en", "ko"]))
        #expect(TranslationDirection.resolve(
            sourceIdentifier: "en", firstLanguageIdentifier: "ja", configuredTargets: ["en", "ko"]
        ) == .init(sourceIdentifier: "en", targetIdentifiers: ["ja"]))
        #expect(TranslationDirection.resolve(
            sourceIdentifier: nil, firstLanguageIdentifier: "ja", configuredTargets: ["en"]
        ) == nil)
        #expect(TranslationDirection.resolve(
            sourceIdentifier: "ja", firstLanguageIdentifier: "ja", configuredTargets: []
        ) == nil)
        #expect(TranslationDirection.firstLanguageIdentifier(preferredLanguages: ["ja-JP", "en-US"]) == "ja")
    }
}
