/// Restores the typed input of an inflected verb or adjective, such as
/// `yatteiru` for 演っている, that no dictionary lists as it is
///
/// The text must begin with the kept part of a base form in the verb or
/// adjective table, such as 演 of 演る; the rest is read as its kana, so a
/// reading is only guessed for words the table has. A reading is kept only
/// when the conversion's own inflection generation gives the text back. A
/// noun before an ending such as になる is looked up in the dictionaries
public struct InflectedFormReadingResolver: Sendable {
    /// Stem readings by the stem as written, the most common first
    private let stemReadingsBySurface: [String: [String]]
    private let maximumStemLength: Int

    /// Kanji the generated forms add after the stem: the 来 of 来る and
    /// those of the joined words and expressions, such as 込 of 込む and
    /// 時点 of 時点で
    private static let followingKanjiReadings: [String: [String]] = {
        var result = ["来": VerbConjugationCandidateGenerator.kuruKanjiReadings]
        let joined: [(reading: String, surface: String)] =
            CompoundVerbRule.all.map { ($0.reading, $0.surface) }
            + ConnectionRule.all.map { ($0.reading, $0.surface) }
            + FollowingExpression.all.map {
                ($0.readingSuffix, $0.surfaceSuffix)
            }
            + JapaneseParticleCandidateGenerator.supplementaryEndings.map {
                ($0.reading, $0.text)
            }
        for (reading, surface) in joined {
            guard let kanji = kanjiReading(in: surface, reading: reading),
                  result[kanji.surface]?.contains(kanji.reading) != true
            else { continue }
            result[kanji.surface, default: []].append(kanji.reading)
        }
        return result
    }()

    private static let maximumFollowingKanjiLength =
        followingKanjiReadings.keys.map(\.count).max() ?? 0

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
    /// reading. `nounReadings` gives the dictionary readings of a noun, and
    /// the readings made from them follow those of the stems
    public func readings(
        for text: String,
        nounReadings: (String) -> [String] = { _ in [] },
        generatedTexts: (String) -> [String]
    ) -> [String] {
        guard ReconversionReadingChoice.kanaReading(of: text) == nil else {
            return []
        }
        let characters = Array(text)
        guard characters.count > 1 else { return [] }
        var result: [String] = []
        var checked = Set<String>()
        /// False once no more readings may be checked
        func check(_ stemReadings: [String], _ restReadings: [String]) -> Bool {
            for stemReading in stemReadings {
                for restReading in restReadings {
                    let reading = stemReading + restReading
                    guard checked.insert(reading).inserted else { continue }
                    guard checked.count <= Self.maximumCheckedReadings else {
                        return false
                    }
                    if generatedTexts(reading).contains(text) {
                        result.append(reading)
                    }
                }
            }
            return true
        }
        // The rest after the stem holds at least the inflected ending
        for length in stride(
            from: min(maximumStemLength, characters.count - 1),
            through: 0,
            by: -1
        ) {
            guard let stemReadings = stemReadingsBySurface[
                String(characters[..<length])
            ] else { continue }
            guard check(
                stemReadings,
                Self.readings(ofRest: characters[length...])
            ) else { return result }
        }
        for noun in JapaneseParticleCandidateGenerator.possibleNouns(of: text) {
            let restReadings = Self.readings(ofRest: characters[noun.count...])
            guard !restReadings.isEmpty else { continue }
            let stemReadings = nounReadings(noun).compactMap {
                $0.allSatisfy(\.isASCII)
                    ? $0
                    : KanaReadingDictionaryKey.value(from: $0)
            }
            guard check(stemReadings, restReadings) else { return result }
        }
        return result
    }

    /// The one run of kanji in a joined word and the part of the reading
    /// left for it by the kana around it, as 違 and `chiga` of に違いない
    private static func kanjiReading(
        in surface: String,
        reading: String
    ) -> (surface: String, reading: String)? {
        func isKana(_ character: Character) -> Bool {
            ReconversionReadingChoice.kanaReading(of: String(character)) != nil
        }
        func romaji(_ kana: Substring) -> String? {
            kana.isEmpty ? "" : KanaReadingDictionaryKey.value(from: String(kana))
        }
        let leading = surface.prefix(while: isKana)
        let rest = surface.dropFirst(leading.count)
        let kanji = rest.prefix { !isKana($0) }
        let trailing = rest.dropFirst(kanji.count)
        guard !kanji.isEmpty, trailing.allSatisfy(isKana),
              let head = romaji(leading), let tail = romaji(trailing),
              reading.hasPrefix(head), reading.hasSuffix(tail),
              reading.count > head.count + tail.count else { return nil }
        return (
            String(kanji),
            String(reading.dropFirst(head.count).dropLast(tail.count))
        )
    }

    /// The romaji of the kana after a stem, with the kanji the forms add
    /// read every way they may be; empty when anything else is in it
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
        var remaining = rest
        while let character = remaining.first {
            if let hiragana = ReconversionReadingChoice.kanaReading(
                of: String(character)
            ) {
                kana += hiragana
                remaining = remaining.dropFirst()
                continue
            }
            // The longest run of kanji that has a reading, as 時点 of 時点で
            let lengths = stride(
                from: min(maximumFollowingKanjiLength, remaining.count),
                to: 0,
                by: -1
            )
            guard appendKana(),
                  let length = lengths.first(where: {
                      followingKanjiReadings[String(remaining.prefix($0))] != nil
                  }),
                  let options = followingKanjiReadings[
                      String(remaining.prefix(length))
                  ] else {
                return []
            }
            remaining = remaining.dropFirst(length)
            results = results.flatMap { reading in options.map { reading + $0 } }
            guard results.count <= maximumCheckedReadings else { return [] }
        }
        return appendKana() ? results : []
    }
}
