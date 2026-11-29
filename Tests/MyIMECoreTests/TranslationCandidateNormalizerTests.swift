import Testing
@testable import MyIMECore

struct TranslationCandidateNormalizerTests {
    @Test
    func extractsMultipleAlternativesWhenTheProviderReturnsThem() {
        #expect(TranslationCandidateNormalizer.wordCandidates(
            from: "love / affection; fondness\nlove"
        ) == ["love", "affection", "fondness"])
    }

    @Test
    func removesLeadingEnglishArticles() {
        #expect(TranslationCandidateNormalizer.wordCandidate(from: "a book") == "book")
        #expect(TranslationCandidateNormalizer.wordCandidate(from: "An apple") == "apple")
        #expect(TranslationCandidateNormalizer.wordCandidate(from: "The cause") == "cause")
    }

    @Test
    func removesSentencePeriodFromWordCandidate() {
        #expect(TranslationCandidateNormalizer.wordCandidate(from: "translation.") == "translation")
        #expect(TranslationCandidateNormalizer.wordCandidate(from: "...") == "...")
    }

    @Test
    func preservesWordsWithoutArticles() {
        #expect(TranslationCandidateNormalizer.wordCandidate(from: "return") == "return")
        #expect(TranslationCandidateNormalizer.wordCandidate(from: "to think") == "to think")
    }

    /// English loses only the capital of a sentence's first word; words
    /// written in capitals of their own keep them
    @Test
    func englishKeepsItsOwnCapitals() {
        #expect(TranslationCandidateNormalizer.wordCandidates(
            from: "Apple / Wi-Fi; API Client; NASA"
        ) == ["apple", "Wi-Fi", "API Client", "NASA"])
    }

    /// Other languages keep their spelling and articles
    @Test
    func otherLanguagesKeepTheirSpelling() {
        #expect(TranslationCandidateNormalizer.wordCandidates(
            from: "Buch", targetIdentifier: "de"
        ) == ["Buch"])
        #expect(TranslationCandidateNormalizer.wordCandidate(
            from: "Die Katze", targetIdentifier: "de"
        ) == "Die Katze")
        #expect(TranslationCandidateNormalizer.wordCandidate(
            from: "りんご", targetIdentifier: "ja"
        ) == "りんご")
    }
}
