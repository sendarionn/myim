/// Leaves emoji out of the conversion candidates; emoji are searched and
/// inserted in the emoji panel only. A candidate that is one emoji goes,
/// text with emoji in it stays, and characters that are text by default,
/// such as digits, `#`, `*`, ©, ™ and ☎, stay as symbols
public enum EmojiSearchCandidateFilter {
    public static func withoutEmoji(_ candidates: [Candidate]) -> [Candidate] {
        candidates.filter { !isStandaloneEmoji($0.commitText) }
    }

    public static func withoutEmoji(_ candidates: [String]) -> [String] {
        candidates.filter { !isStandaloneEmoji($0) }
    }

    /// Fuzzy matches without their emoji; a match left with none is dropped
    public static func withoutEmoji(
        _ tiers: [[FuzzyConversionMatch]]
    ) -> [[FuzzyConversionMatch]] {
        tiers.map { matches in
            matches.compactMap { match in
                let candidates = withoutEmoji(match.candidates)
                guard !candidates.isEmpty else { return nil }
                guard candidates.count != match.candidates.count else { return match }
                return FuzzyConversionMatch(
                    reading: match.reading,
                    candidates: candidates,
                    distance: match.distance,
                    isLearnable: match.isLearnable,
                    sourceTokens: match.sourceTokens,
                    sourceReadings: match.sourceReadings,
                    origin: match.origin
                )
            }
        }
    }

    /// One character shown as an emoji: emoji presentation, the emoji
    /// variation selector, a keycap, a skin tone, a ZWJ sequence or a flag
    public static func isStandaloneEmoji(_ value: String) -> Bool {
        guard value.count == 1 else { return false }
        let scalars = value.unicodeScalars
        if scalars.contains(where: {
            $0.value == 0xFE0F || $0.value == 0x20E3 || $0.value == 0x200D
                || $0.properties.isEmojiModifier
        }) {
            return true
        }
        return scalars.contains { $0.properties.isEmojiPresentation }
    }
}
