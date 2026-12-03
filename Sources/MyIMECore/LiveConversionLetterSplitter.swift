import Foundation

/// Finds the words kept as typed among letters typed together, as iPhone
/// in iPhonewokatta, so the romaji around them is converted. Only the
/// letters' case says where a word is: a word starts at a capital, or at
/// the i or e just before it, as in iPhone or eBay, when the romaji before
/// still reads without it, and ends where romaji starting with a particle follows, as wo,
/// or after two or more capitals followed by lowercase romaji, as API or
/// ChatGPT. Letters that read as romaji as a whole, as Kyou or KYOUHA,
/// stay romaji unless capitals so end before romaji or a capital comes
/// between lowercase letters, as in iPad or YouTube, and letters with no
/// capital are not split; when any part between the words does not read
/// as romaji, nothing is split
public enum LiveConversionLetterSplitter {
    public struct Part: Equatable, Sendable {
        public let text: String
        public let isRomaji: Bool

        public init(_ text: String, isRomaji: Bool) {
            self.text = text
            self.isRomaji = isRomaji
        }
    }

    /// Romaji a Japanese part often starts with after a word kept as typed
    static let particles = [
        "wo", "ga", "ha", "wa", "ni", "de", "to", "no", "mo", "he", "ya",
        "kara", "made", "yori", "dake", "demo", "nado", "toka"
    ]

    /// The parts of `letters`, nil when they are not split.
    /// `readsAsRomaji(text, isLast)` says whether a part reads as romaji;
    /// the last part may be romaji still being typed
    public static func parts(
        of letters: String,
        isLast: Bool,
        readsAsRomaji: (String, Bool) -> Bool
    ) -> [Part]? {
        let characters = Array(letters)
        guard characters.contains(where: \.isUppercase) else { return nil }
        if readsAsRomaji(letters, isLast),
           !hasCapitalsBeforeRomaji(characters),
           !hasCapitalBetweenLowercase(characters) {
            return nil
        }
        var parts: [Part] = []
        var position = 0
        while position < characters.count {
            guard let capital = firstCapital(in: characters, from: position) else {
                let rest = String(characters[position...])
                guard readsAsRomaji(rest, isLast) else { return nil }
                parts.append(Part(rest, isRomaji: true))
                break
            }
            let start = wordStart(
                in: characters,
                capital: capital,
                after: position,
                readsAsRomaji: readsAsRomaji
            )
            if start > position {
                let romaji = String(characters[position..<start])
                guard readsAsRomaji(romaji, false) else { return nil }
                parts.append(Part(romaji, isRomaji: true))
            }
            let end = wordEnd(
                in: characters,
                from: start,
                isLast: isLast,
                readsAsRomaji: readsAsRomaji
            )
            parts.append(Part(String(characters[start..<end]), isRomaji: false))
            position = end
        }
        // Split only where a word was found among romaji
        guard parts.contains(where: \.isRomaji) else { return nil }
        return parts
    }

    /// Two or more capitals followed by lowercase letters, as APIwo
    private static func hasCapitalsBeforeRomaji(_ characters: [Character]) -> Bool {
        guard characters.count >= 3 else { return false }
        return (2..<characters.count).contains {
            characters[$0].isLowercase && characters[$0 - 1].isUppercase
                && characters[$0 - 2].isUppercase
        }
    }

    /// The i of iPhone or the e of eBay starts the word, when the romaji
    /// before reads without it
    private static func wordStart(
        in characters: [Character],
        capital: Int,
        after position: Int,
        readsAsRomaji: (String, Bool) -> Bool
    ) -> Int {
        guard capital > position, "ie".contains(characters[capital - 1]) else {
            return capital
        }
        let before = capital - 1
        return before == position
            || readsAsRomaji(String(characters[position..<before]), false)
            ? before
            : capital
    }

    /// A capital between lowercase letters, as iPad or YouTube
    private static func hasCapitalBetweenLowercase(_ characters: [Character]) -> Bool {
        guard characters.count >= 3 else { return false }
        return (1..<(characters.count - 1)).contains {
            characters[$0].isUppercase && characters[$0 - 1].isLowercase
                && characters[$0 + 1].isLowercase
        }
    }

    private static func firstCapital(in characters: [Character], from start: Int) -> Int? {
        (start..<characters.count).first { characters[$0].isUppercase }
    }

    /// Where the word from `start` ends: the first place romaji follows as
    /// described above, or the end of the letters
    private static func wordEnd(
        in characters: [Character],
        from start: Int,
        isLast: Bool,
        readsAsRomaji: (String, Bool) -> Bool
    ) -> Int {
        guard start + 1 < characters.count else { return characters.count }
        for end in (start + 1)..<characters.count where characters[end].isLowercase {
            let afterCapitals = end - 2 >= start
                && characters[end - 1].isUppercase && characters[end - 2].isUppercase
            let rest = String(characters[end...]).lowercased()
            let startsWithParticle = particles.contains { rest.hasPrefix($0) }
            guard afterCapitals || startsWithParticle,
                  romajiFollows(in: characters, from: end, isLast: isLast, readsAsRomaji: readsAsRomaji)
            else { continue }
            return end
        }
        return characters.count
    }

    /// The letters from `start` to the next word read as romaji
    private static func romajiFollows(
        in characters: [Character],
        from start: Int,
        isLast: Bool,
        readsAsRomaji: (String, Bool) -> Bool
    ) -> Bool {
        guard let next = firstCapital(in: characters, from: start) else {
            return readsAsRomaji(String(characters[start...]), isLast)
        }
        let wordStart = wordStart(
            in: characters,
            capital: next,
            after: start,
            readsAsRomaji: readsAsRomaji
        )
        return wordStart > start
            && readsAsRomaji(String(characters[start..<wordStart]), false)
    }
}
