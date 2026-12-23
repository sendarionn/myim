/// Restores the typed input of an inflected verb or adjective, such as
/// `yatteiru` for 演っている, that no dictionary lists as it is
///
/// The text must begin with the kept part of a base form in the verb or
/// adjective table, such as 演 of 演る; the rest is read as its kana, so a
/// reading is only guessed for words the table has. A reading is kept only
/// when the conversion's own inflection generation gives the text back
public struct InflectedFormReadingResolver: Sendable {
    /// Stem readings by the stem as written, the most common first
    private let stemReadingsBySurface: [String: [String]]
    private let maximumStemLength: Int

    /// Kanji the generated forms add after the stem: the 来 of 来る and the
    /// heads of joined verbs such as 込 of 込む
    private static let followingKanjiReadings: [Character: [String]] = {
        var result: [Character: [String]] = [
            "来": VerbConjugationCandidateGenerator.kuruKanjiReadings
        ]
        for rule in CompoundVerbRule.all {
            let kana = String(rule.surface.reversed().prefix {
                ReconversionReadingChoice.kanaReading(of: String($0)) != nil
            }.reversed())
            let head = rule.surface.dropLast(kana.count)
            guard head.count == 1, let character = head.first,
                  let kanaReading = KanaReadingDictionaryKey.value(from: kana),
                  rule.reading.hasSuffix(kanaReading) else { continue }
            let reading = String(rule.reading.dropLast(kanaReading.count))
            if result[character]?.contains(reading) != true {
                result[character, default: []].append(reading)
            }
        }
        return result
    }()

    /// Bounds the forward generation run for one text
    private static let maximumCheckedReadings = 64

    public init(
        verbConjugations: VerbConjugationDictionary,
        adjectiveDictionary: JapaneseAdjectiveDictionary
    ) {
        var stems: [String: [(reading: String, cost: Int)]] = [:]
        for entry in verbConjugations.allEntries {
            guard let stem = VerbConjugationCandidateGenerator.stem(of: entry)
            else { continue }
            stems[stem.surface, default: []].append((stem.reading, entry.cost))
        }
        // The adjective table has no costs comparable with the verbs', so
        // adjectives follow the verbs of the same stem in source order
        for entry in adjectiveDictionary.iAdjectiveEntries {
            guard let stem = JapaneseAdjectiveInflectionCandidateGenerator.stem(
                reading: entry.reading,
                surface: entry.surface
            ) else { continue }
            stems[stem.surface, default: []].append((stem.reading, .max))
        }
        var readingsBySurface: [String: [String]] = [:]
        for (surface, values) in stems {
            var seen = Set<String>()
            readingsBySurface[surface] = values.enumerated().sorted {
                ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset)
            }.map(\.element.reading).filter { seen.insert($0).inserted }
        }
        stemReadingsBySurface = readingsBySurface
        maximumStemLength = readingsBySurface.keys.map(\.count).max() ?? 0
    }

    /// Readings whose forms from `generatedTexts` include `text` exactly,
    /// those of the longest stem first; a kana-only text is left to its own
    /// reading
    public func readings(
        for text: String,
        generatedTexts: (String) -> [String]
    ) -> [String] {
        guard ReconversionReadingChoice.kanaReading(of: text) == nil else {
            return []
        }
        let characters = Array(text)
        guard characters.count > 1 else { return [] }
        var result: [String] = []
        var checked = Set<String>()
        // The rest after the stem holds at least the inflected ending
        for length in stride(
            from: min(maximumStemLength, characters.count - 1),
            through: 0,
            by: -1
        ) {
            guard let stemReadings = stemReadingsBySurface[
                String(characters[..<length])
            ] else { continue }
            let restReadings = Self.readings(ofRest: characters[length...])
            for stemReading in stemReadings {
                for restReading in restReadings {
                    let reading = stemReading + restReading
                    guard checked.insert(reading).inserted else { continue }
                    guard checked.count <= Self.maximumCheckedReadings else {
                        return result
                    }
                    if generatedTexts(reading).contains(text) {
                        result.append(reading)
                    }
                }
            }
        }
        return result
    }

    /// The romaji of the kana after a stem, with each kanji the forms add
    /// read every way it may be; empty when anything else is in it
    private static func readings(ofRest rest: ArraySlice<Character>) -> [String] {
        var results = [""]
        var kana = ""
        func appendKana() -> Bool {
            guard !kana.isEmpty else { return true }
            guard let romaji = KanaReadingDictionaryKey.value(from: kana) else {
                return false
            }
            results = results.map { $0 + romaji }
            kana = ""
            return true
        }
        for character in rest {
            if let hiragana = ReconversionReadingChoice.kanaReading(
                of: String(character)
            ) {
                kana += hiragana
                continue
            }
            guard appendKana(),
                  let options = followingKanjiReadings[character] else {
                return []
            }
            results = results.flatMap { reading in options.map { reading + $0 } }
        }
        return appendKana() ? results : []
    }
}
