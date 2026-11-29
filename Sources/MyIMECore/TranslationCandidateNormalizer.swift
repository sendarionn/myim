import Foundation

/// Words and phrases out of a translation. Translations into English lose a
/// leading article and the capital a translation gives the first word of
/// a sentence, as Apple for りんご; words written in capitals of their own,
/// as Wi-Fi or NASA, and every other language keep their spelling
public enum TranslationCandidateNormalizer {
    public static func wordCandidates(
        from translation: String,
        targetIdentifier: String = "en"
    ) -> [String] {
        let separators = CharacterSet.newlines.union(
            CharacterSet(charactersIn: "/／;；")
        )
        var seen = Set<String>()
        return translation
            .components(separatedBy: separators)
            .compactMap { wordCandidate(from: $0, targetIdentifier: targetIdentifier) }
            .filter { seen.insert($0).inserted }
    }

    public static func wordCandidate(
        from translation: String,
        targetIdentifier: String = "en"
    ) -> String? {
        var value = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let isEnglish = Locale.Language(identifier: targetIdentifier).languageCode?.identifier == "en"

        if isEnglish {
            let lowercased = value.lowercased()
            for article in ["a ", "an ", "the "] where lowercased.hasPrefix(article) {
                value.removeFirst(article.count)
                break
            }
        }
        if value.hasSuffix("."), !value.hasSuffix("...") {
            value.removeLast()
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if isEnglish, isCapitalizedOnlyAtTheStart(value) {
            value = value.lowercased()
        }
        return value.isEmpty ? nil : value
    }

    /// Apple or Good morning, but not Wi-Fi, NASA or iPhone
    private static func isCapitalizedOnlyAtTheStart(_ value: String) -> Bool {
        guard let first = value.first, first.isUppercase else { return false }
        return !value.dropFirst().contains { $0.isUppercase }
    }
}
