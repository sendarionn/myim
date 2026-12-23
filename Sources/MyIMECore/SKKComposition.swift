import Foundation

/// A composition begun with a capital typed with Shift in SKK mode: the
/// first capital starts the conversion and the first capital after a
/// lowercase letter marks where the okurigana start, as `KaKu` does for
/// か + く, 書く, and `TORituKe` for とりつ + け. It keeps the keys as typed
/// and reads the stem and the okurigana from them, so they always agree
public struct SKKComposition: Equatable, Sendable {
    /// The keys as typed, capitals kept
    public private(set) var typed: String

    public init(firstLetter: Character) {
        typed = String(firstLetter)
    }

    /// The keys as typed, as left by an edit
    public init(typed: String) {
        self.typed = typed
    }

    /// The keys as romaji, which is what the composition holds
    public var romaji: String { typed.lowercased() }

    /// Where the okurigana start in `typed`: the first capital after a
    /// lowercase letter. Capitals typed together at the start, as the TOR of
    /// TORituKe, are the stem, and capitals alone, as SKK, mark nothing. It
    /// follows the keys, so it is found again after Delete
    public var okuriganaStart: Int? {
        var seenLowercase = false
        for (index, character) in typed.enumerated() {
            if character.isLowercase {
                seenLowercase = true
            } else if seenLowercase, character.isUppercase {
                return index
            }
        }
        return nil
    }

    /// A key typed at the end
    public mutating func type(_ character: Character) {
        typed.append(character)
    }

    /// The keys after Delete left `length` of them
    public mutating func shorten(to length: Int) {
        typed = String(typed.prefix(length))
    }

    /// The keys in `range` deleted, the rest kept as typed; false, with
    /// nothing changed, when the range is not among the keys
    @discardableResult
    public mutating func remove(_ range: Range<Int>) -> Bool {
        var keys = Array(typed)
        guard range.lowerBound >= 0, range.upperBound <= keys.count else { return false }
        keys.removeSubrange(range)
        typed = String(keys)
        return true
    }

    /// The romaji before and after the okurigana mark
    public var parts: (stem: String, okurigana: String) {
        let romaji = Array(self.romaji)
        guard let start = okuriganaStart, start < romaji.count else {
            return (self.romaji, "")
        }
        return (String(romaji[..<start]), String(romaji[start...]))
    }

    public struct Reading: Equatable, Sendable {
        public let stem: String
        public let okurigana: String
        /// The SKK dictionary key of okuri-ari entries, as かk
        public let okuriAriKey: String
    }

    /// The kana of the stem and the okurigana, once both read as kana
    public func reading(converter: RomajiConverter = RomajiConverter()) -> Reading? {
        let parts = parts
        guard !parts.okurigana.isEmpty,
              let stem = converter.hiragana(from: parts.stem),
              let okurigana = converter.hiragana(from: parts.okurigana),
              let letter = parts.okurigana.first else { return nil }
        return Reading(stem: stem, okurigana: okurigana, okuriAriKey: stem + String(letter))
    }
}

/// Conversion candidates for an SKK composition, given `standard`, the
/// ordinary words that read exactly as typed. Without okurigana they are
/// those, in their order. With okurigana,
/// as `KaKu`, the okurigana say what is meant, so the SKK dictionaries'
/// okuri-ari entries for かk come first in the dictionaries' order, with the
/// okurigana after them, whatever the ordinary ranking or learning; then
/// the ordinary candidates of the whole reading that end in the okurigana
/// and convert the stem, so 書く and 描く stay while 角 and かく go. The
/// reading in hiragana is never offered, and words chosen before go first
/// by `recencyRanks`. Nothing else is added: with no candidate, Return
/// commits the keys as typed
public enum SKKCandidateComposer {
    /// One candidate per text, in the order first found, keeping where
    /// each of the same text came from, as an okuri-ari entry and the
    /// ordinary dictionary both
    static func merged(_ candidates: [Candidate]) -> [Candidate] {
        var result: [Candidate] = []
        var indexByText: [String: Int] = [:]
        for candidate in candidates {
            if let index = indexByText[candidate.storageText] {
                result[index] = result[index].mergingOrigins(from: candidate)
            } else {
                indexByText[candidate.storageText] = result.count
                result.append(candidate)
            }
        }
        return result
    }

    public static func candidates(
        input: String,
        composition: SKKComposition,
        standard: [Candidate],
        recencyRanks: [String: Int] = [:],
        okuriAri: (String) -> [String],
        converter: RomajiConverter = RomajiConverter()
    ) -> [Candidate] {
        // The reading itself in hiragana is no conversion, so it is not
        // offered; Return commits the keys as typed
        let readingKana = converter.hiragana(from: composition.romaji)
        func ranked(_ candidates: [Candidate]) -> [Candidate] {
            let words = merged(candidates.filter { $0.storageText != readingKana })
            let byText = Dictionary(uniqueKeysWithValues: words.map { ($0.storageText, $0) })
            return CandidateRecencyOrderer.ordered(words.map(\.storageText), ranks: recencyRanks)
                .compactMap { byText[$0] }
        }
        // `standard` holds only words that read exactly as typed
        guard composition.okuriganaStart != nil else { return ranked(standard) }
        // The okurigana are still being typed
        guard let reading = composition.reading(converter: converter) else { return [] }
        let stemKatakana = converter.katakana(from: composition.parts.stem)
        var result: [Candidate] = []
        func append(_ candidate: Candidate) {
            result.append(candidate)
        }
        for word in okuriAri(reading.okuriAriKey) {
            append(Candidate(
                storageText: word + reading.okurigana,
                source: .importedDictionary,
                reading: input
            ))
        }
        for candidate in standard where candidate.storageText.hasSuffix(reading.okurigana) {
            let converted = String(candidate.storageText.dropLast(reading.okurigana.count))
            guard !converted.isEmpty, converted != reading.stem, converted != stemKatakana
            else { continue }
            append(candidate)
        }
        // Chosen before, a word goes first; the rest keep the dictionaries'
        // order
        return ranked(result)
    }

    /// Learned words of ASCII letters and digits the keys begin, after the
    /// SKK candidates and whatever the okurigana: a capital in them is no
    /// okurigana, as the G of ChatGPT. One already offered keeps its place;
    /// one chosen before comes first among them
    public static func appendingLearnedAlphanumerics(
        _ learned: [Candidate],
        to candidates: [Candidate],
        recencyRanks: [String: Int] = [:]
    ) -> [Candidate] {
        let offered = Set(candidates.map(\.storageText))
        let words = merged(learned.filter { !offered.contains($0.storageText) })
        let byText = Dictionary(uniqueKeysWithValues: words.map { ($0.storageText, $0) })
        return candidates + CandidateRecencyOrderer.ordered(
            words.map(\.storageText),
            ranks: recencyRanks
        ).compactMap { byText[$0] }
    }

    /// English completions of the keys as typed, after the SKK candidates:
    /// a capital in an English word is no okurigana, so they are not
    /// narrowed by it, and the Japanese candidates keep reading exactly as
    /// typed. One already offered is not repeated; one chosen before comes
    /// first among them
    public static func appendingEnglish(
        _ english: [String],
        to candidates: [Candidate],
        reading: String,
        recencyRanks: [String: Int] = [:]
    ) -> [Candidate] {
        var offered = Set(candidates.map(\.storageText))
        let added = CandidateRecencyOrderer.ordered(english, ranks: recencyRanks)
            .filter { offered.insert($0).inserted }
        return candidates + added.map {
            Candidate(storageText: $0, source: .englishCompletion, reading: reading)
        }
    }
}
