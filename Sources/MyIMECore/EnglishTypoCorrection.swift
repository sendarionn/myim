import Foundation

/// English words the spelling service guesses for a misspelled word, such
/// as `the` for `teh`, offered among the second panel's corrections
///
/// Guesses are kept only within a Damerau-Levenshtein distance that grows
/// with the input, so short inputs are not corrected far, and are ordered
/// by that distance and then by how likely the slip is on a QWERTY
/// keyboard. The Japanese weights for vowels, voicing and ん do not apply
public enum EnglishTypoCorrection {
    public static let minimumInputLength = 3
    public static let maximumCandidateCount = 4

    /// A single word of ASCII letters, long enough to correct
    public static func accepts(_ input: String) -> Bool {
        input.count >= minimumInputLength && isASCIILetters(input)
    }

    public static func maximumDistance(forLength length: Int) -> Int {
        length <= 4 ? 1 : 2
    }

    /// Corrections of the typed word, as second panel matches of their
    /// corrected spelling, so only that spelling is learned
    public static func matches(
        typedInput: String,
        guesses: [String],
        excluding visibleCandidates: Set<String>,
        limit: Int = maximumCandidateCount
    ) -> [FuzzyConversionMatch] {
        guard accepts(typedInput), limit > 0 else { return [] }
        let typed = Array(typedInput.lowercased())
        let maximum = maximumDistance(forLength: typed.count)
        var seen = Set<String>()
        var scored: [(match: FuzzyConversionMatch, weight: Double, order: Int)] = []
        for (order, guess) in guesses.enumerated() {
            guard isASCIILetters(guess) else { continue }
            let corrected = guess.lowercased()
            guard corrected != typedInput.lowercased() else { continue }
            let (distance, weight) = score(typed, Array(corrected))
            guard distance <= maximum else { continue }
            let text = restoreCase(typedInput: typedInput, in: guess)
            // The same word in another case is offered once, as guessed first
            guard !visibleCandidates.contains(text),
                  seen.insert(corrected).inserted else { continue }
            scored.append((
                FuzzyConversionMatch(
                    reading: corrected,
                    candidates: [text],
                    distance: distance,
                    origin: .englishCorrection
                ),
                weight,
                order
            ))
        }
        return scored.sorted {
            ($0.match.distance, $0.weight, $0.order)
                < ($1.match.distance, $1.weight, $1.order)
        }
        .prefix(limit)
        .map(\.match)
    }

    /// The case typed carries over where it is clear: all lowercase keeps
    /// the dictionary's spelling, a capital first letter or all capitals
    /// are kept, and mixed case keeps the dictionary's spelling
    public static func restoreCase(
        typedInput: String,
        in word: String
    ) -> String {
        let letters = Array(typedInput)
        guard let first = letters.first else { return word }
        let rest = letters.dropFirst()
        if letters.count >= 2, letters.allSatisfy(\.isUppercase) {
            return word.uppercased()
        }
        if first.isUppercase, rest.allSatisfy(\.isLowercase) {
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return word
    }

    /// Edit distance counting a swap of neighbouring letters, or of the
    /// letters in three in a row, as one edit, and a cost for ordering
    /// corrections of the same distance
    static func score(
        _ source: [Character],
        _ target: [Character]
    ) -> (distance: Int, weight: Double) {
        if let weight = threeLetterTransposition(source, target) {
            return (1, weight)
        }
        let rows = source.count + 1
        let columns = target.count + 1
        var distance = Array(
            repeating: Array(repeating: 0, count: columns),
            count: rows
        )
        var weight = Array(
            repeating: Array(repeating: 0.0, count: columns),
            count: rows
        )
        for i in 0..<rows {
            distance[i][0] = i
            weight[i][0] = Double(i)
        }
        for j in 0..<columns {
            distance[0][j] = j
            weight[0][j] = Double(j)
        }
        guard rows > 1, columns > 1 else {
            return (distance[rows - 1][columns - 1], weight[rows - 1][columns - 1])
        }
        for i in 1..<rows {
            for j in 1..<columns {
                let s = source[i - 1]
                let t = target[j - 1]
                var options: [(Int, Double)] = [
                    // A letter typed twice, as in `helllo`, is a light slip
                    (
                        distance[i - 1][j] + 1,
                        weight[i - 1][j] + (i >= 2 && source[i - 2] == s ? 0.5 : 1)
                    ),
                    (distance[i][j - 1] + 1, weight[i][j - 1] + 1),
                    (
                        distance[i - 1][j - 1] + (s == t ? 0 : 1),
                        weight[i - 1][j - 1] + (s == t ? 0 : substitutionWeight(s, t))
                    )
                ]
                if i >= 2, j >= 2, s == target[j - 2], source[i - 2] == t, s != t {
                    options.append((
                        distance[i - 2][j - 2] + 1,
                        weight[i - 2][j - 2] + 0.5
                    ))
                }
                let best = options.min { ($0.0, $0.1) < ($1.0, $1.1) }!
                distance[i][j] = best.0
                weight[i][j] = best.1
            }
        }
        return (distance[rows - 1][columns - 1], weight[rows - 1][columns - 1])
    }

    /// A key beside the intended one is a likelier slip than one far away
    private static func substitutionWeight(
        _ typed: Character,
        _ intended: Character
    ) -> Double {
        guard let keys = RomajiKeyboardGeometry.typoDistance(
            from: typed,
            to: intended
        ) else { return 1 }
        return keys <= 1.1 ? 0.6 : 1
    }

    /// Three letters in a row typed in another order, as `wierd` reads
    /// `weird` only by moving one letter over two
    private static func threeLetterTransposition(
        _ source: [Character],
        _ target: [Character]
    ) -> Double? {
        guard source.count == target.count else { return nil }
        let differing = source.indices.filter { source[$0] != target[$0] }
        guard let first = differing.first, let last = differing.last,
              differing.count >= 2, last - first == 2 else { return nil }
        let typed = source[first...last].sorted()
        let intended = target[first...last].sorted()
        return typed == intended ? 0.9 : nil
    }

    private static func isASCIILetters(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.isASCII && CharacterSet.letters.contains($0)
        }
    }
}
