/// A particle composition and the dictionary candidate it was built on
public struct ParticleComposition: Equatable, Sendable {
    public let text: String
    /// The dictionary candidate before the particle, such as 私 in 私は
    public let base: String
    /// The romaji reading the base candidate was looked up with
    public let baseReading: String
    /// Made by an expression or rule that follows the plain particles
    let isSupplementary: Bool

    public init(text: String, base: String, baseReading: String) {
        self.init(
            text: text, base: base, baseReading: baseReading,
            isSupplementary: false
        )
    }

    init(
        text: String,
        base: String,
        baseReading: String,
        isSupplementary: Bool
    ) {
        self.text = text
        self.base = base
        self.baseReading = baseReading
        self.isSupplementary = isSupplementary
    }
}

public enum JapaneseParticleCandidateGenerator {
    // 選定根拠はdocs/JAPANESE_PARTICLE_SOURCES.mdを参照
    /// Runtime dictionaries do not retain POS data, so connections are
    /// judged from how the candidate is written
    private enum WordCondition: Equatable, Sendable {
        /// Kanji and katakana only, as nouns are written
        case nounLikeByScript
        /// Nouns and na-adjective stems such as 学生 and 便利, and
        /// i-adjectives such as 美しい; verbs end in an u-row kana and kana
        /// words cannot be told apart, so neither is joined
        case copulaStemByScript
        /// Nouns and pronouns, excluding words known to be adjectives
        case nounPhraseByScript
        case naAdjectiveStem
        case iAdjective
        /// Nouns that the verb table has followed by する, such as 確認
        case suruNoun
    }

    private struct Particle: Sendable {
        let reading: String
        let text: String
        let leadingConnection: WordCondition?
        /// The words this ending may follow; nil joins any word
        let trailingConnection: WordCondition?
        let minimumStemLength: Int
        /// Whether は and も may follow, as in については
        let takesTopicParticle: Bool

        init(
            reading: String,
            text: String,
            leadingConnection: WordCondition? = nil,
            trailingConnection: WordCondition? = nil,
            minimumStemLength: Int = 2,
            takesTopicParticle: Bool = false
        ) {
            self.reading = reading
            self.text = text
            self.leadingConnection = leadingConnection
            self.trailingConnection = trailingConnection
            self.minimumStemLength = minimumStemLength
            self.takesTopicParticle = takesTopicParticle
        }
    }

    /// Copula and sentence endings that follow a noun or adjective as a
    /// whole input, such as `kouhodearu` 候補である; だ and its forms follow
    /// nouns and na-adjective stems only, since 美しいだ and 美しいでした are
    /// not Japanese
    private static let copulaEndings: [Particle] = [
        Particle(reading: "desu", text: "です", trailingConnection: .copulaStemByScript),
        Particle(reading: "desuka", text: "ですか", trailingConnection: .copulaStemByScript),
        Particle(reading: "desune", text: "ですね", trailingConnection: .copulaStemByScript),
        Particle(reading: "desuyo", text: "ですよ", trailingConnection: .copulaStemByScript),
        Particle(reading: "deshou", text: "でしょう", trailingConnection: .copulaStemByScript),
        Particle(reading: "darou", text: "だろう", trailingConnection: .copulaStemByScript),
        Particle(reading: "kamoshirenai", text: "かもしれない", trailingConnection: .copulaStemByScript),
        Particle(reading: "deshita", text: "でした", trailingConnection: .nounLikeByScript),
        // Short readings ending in da are common words, so だ follows
        // stems of four letters or more, as kouho and benri are
        Particle(
            reading: "da",
            text: "だ",
            trailingConnection: .nounLikeByScript,
            minimumStemLength: 4
        ),
        Particle(reading: "datta", text: "だった", trailingConnection: .nounLikeByScript),
        Particle(reading: "dearu", text: "である", trailingConnection: .nounLikeByScript),
        Particle(reading: "deatta", text: "であった", trailingConnection: .nounLikeByScript),
        Particle(reading: "dehanai", text: "ではない", trailingConnection: .nounLikeByScript),
        Particle(reading: "janai", text: "じゃない", trailingConnection: .nounLikeByScript),
        Particle(reading: "dehanakatta", text: "ではなかった", trailingConnection: .nounLikeByScript),
        Particle(reading: "janakatta", text: "じゃなかった", trailingConnection: .nounLikeByScript),
        Particle(reading: "dehaarimasen", text: "ではありません", trailingConnection: .nounLikeByScript),
        Particle(reading: "dayo", text: "だよ", trailingConnection: .nounLikeByScript),
        Particle(reading: "dayone", text: "だよね", trailingConnection: .nounLikeByScript),
        Particle(reading: "nara", text: "なら", trailingConnection: .nounLikeByScript),
        Particle(reading: "deareba", text: "であれば", trailingConnection: .nounLikeByScript),
        Particle(reading: "dattara", text: "だったら", trailingConnection: .nounLikeByScript),
        Particle(reading: "nohazuda", text: "のはずだ", trailingConnection: .nounLikeByScript),
        Particle(reading: "dasouda", text: "だそうだ", trailingConnection: .nounLikeByScript),
        Particle(reading: "dearubeki", text: "であるべき", trailingConnection: .nounLikeByScript),
        Particle(reading: "dearukamoshirenai", text: "であるかもしれない", trailingConnection: .nounLikeByScript),
    ]

    private static let particles: [Particle] = copulaEndings + [
        Particle(reading: "wotsuujite", text: "を通じて"),
        Particle(reading: "wotooshite", text: "を通して"),
        Particle(reading: "nikurabete", text: "に比べて"),
        Particle(reading: "nikanshite", text: "に関して", takesTopicParticle: true),
        Particle(reading: "nitaishite", text: "に対して", takesTopicParticle: true),
        Particle(reading: "nitsurete", text: "につれて"),
        Particle(reading: "womegutte", text: "をめぐって"),
        Particle(
            reading: "toshiteno",
            text: "としての",
            trailingConnection: .nounPhraseByScript
        ),
        Particle(
            reading: "nitsuite",
            text: "について",
            trailingConnection: .nounPhraseByScript,
            takesTopicParticle: true
        ),
        Particle(reading: "notameni", text: "のために"),
        Particle(reading: "niyotte", text: "によって", takesTopicParticle: true),
        Particle(reading: "nioite", text: "において", takesTopicParticle: true),
        Particle(
            reading: "nitotte",
            text: "にとって",
            trailingConnection: .nounPhraseByScript,
            takesTopicParticle: true
        ),
        Particle(
            reading: "toshite",
            text: "として",
            trailingConnection: .nounPhraseByScript,
            takesTopicParticle: true
        ),
        Particle(reading: "woukete", text: "を受けて"),
        Particle(reading: "nitsuki", text: "につき"),
        Particle(reading: "niyoru", text: "による"),
        Particle(reading: "notame", text: "のため"),
        Particle(reading: "bakari", text: "ばかり"),
        Particle(reading: "shika", text: "しか"),
        Particle(reading: "gurai", text: "ぐらい"),
        Particle(reading: "kurai", text: "くらい"),
        Particle(reading: "dake", text: "だけ"),
        Particle(reading: "hodo", text: "ほど"),
        Particle(reading: "koso", text: "こそ"),
        Particle(reading: "sae", text: "さえ"),
        Particle(reading: "nite", text: "にて"),
        Particle(reading: "node", text: "ので"),
        Particle(reading: "noni", text: "のに"),
        Particle(reading: "kara", text: "から"),
        Particle(reading: "made", text: "まで"),
        Particle(reading: "yori", text: "より"),
        Particle(reading: "wo", text: "を"),
        Particle(reading: "ni", text: "に"),
        Particle(reading: "ha", text: "は"),
        Particle(reading: "ga", text: "が"),
        Particle(reading: "de", text: "で"),
        Particle(reading: "to", text: "と"),
        Particle(
            reading: "no",
            text: "の",
            leadingConnection: .nounLikeByScript
        ),
        Particle(reading: "mo", text: "も"),
        Particle(reading: "he", text: "へ"),
        Particle(reading: "ya", text: "や"),
        Particle(reading: "ka", text: "か"),
        Particle(reading: "ne", text: "ね"),
        Particle(reading: "yo", text: "よ"),
        Particle(
            reading: "na",
            text: "な",
            trailingConnection: .naAdjectiveStem
        ),
        Particle(
            reading: "na",
            text: "な",
            trailingConnection: .iAdjective
        )
    ]

    /// は and も joined once to the expressions that take them; the word
    /// before must be a noun phrase whichever the expression is
    private static let topicExpressions: [Particle] = particles
        .filter(\.takesTopicParticle)
        .flatMap { expression in
            [("ha", "は"), ("mo", "も")].map { reading, text in
                Particle(
                    reading: expression.reading + reading,
                    text: expression.text + text,
                    trailingConnection: .nounPhraseByScript,
                    minimumStemLength: expression.minimumStemLength
                )
            }
        }

    /// Expressions placed after the ones above, so they neither move those
    /// nor take their place under the limit. The short suffixes follow stems
    /// of four letters or more, as other words end in the same letters
    private static let supplementaryExpressions: [Particle] = (
        nounExpressions + nounSuffixes + suruNounSuffixes
            + naAdjectiveExpressions
    ).sorted { $0.reading.count > $1.reading.count }

    private static let nounExpressions: [Particle] = [
        ("nomi", "のみ"), ("igai", "以外"), ("madeni", "までに"),
        ("nimotozuite", "に基づいて"), ("nioujite", "に応じて"),
        ("nitomonatte", "に伴って"), ("nisotte", "に沿って"),
        ("tohakotonari", "とは異なり")
    ].map { reading, text in
        Particle(
            reading: reading, text: text,
            trailingConnection: .nounPhraseByScript
        )
    }

    /// Two particles that follow a noun in a row, as in 東京への. Only the
    /// pairs listed are joined, after every expression above. Pairs that
    /// many words end like, such as でも and とも, follow stems of three
    /// letters or more
    private static let particlePairs: [Particle] = [
        ("heno", "への", 2), ("karano", "からの", 2), ("madeno", "までの", 2),
        ("deno", "での", 3), ("tono", "との", 3),
        ("niha", "には", 3), ("nimo", "にも", 3),
        ("deha", "では", 3), ("demo", "でも", 3),
        ("toha", "とは", 3), ("tomo", "とも", 3),
        ("heha", "へは", 3), ("hemo", "へも", 3),
        ("karaha", "からは", 3), ("karamo", "からも", 3),
        ("madeha", "までは", 3), ("mademo", "までも", 3),
        ("yoriha", "よりは", 3), ("yorimo", "よりも", 3),
        ("dakeno", "だけの", 3), ("dakede", "だけで", 3),
        ("dakeha", "だけは", 3), ("dakega", "だけが", 3),
        ("dakewo", "だけを", 3), ("dakeni", "だけに", 3)
    ].map { reading, text, minimumStemLength in
        Particle(
            reading: reading, text: text,
            trailingConnection: .nounPhraseByScript,
            minimumStemLength: minimumStemLength
        )
    }.sorted { $0.reading.count > $1.reading.count }

    private static let nounSuffixes: [Particle] = [
        ("mae", "前"), ("go", "後"), ("you", "用"), ("muke", "向け"),
        ("betsu", "別"), ("goto", "ごと")
    ].map { reading, text in
        Particle(
            reading: reading, text: text,
            trailingConnection: .nounPhraseByScript, minimumStemLength: 4
        )
    }

    /// Suffixes for something in progress or done
    private static let suruNounSuffixes: [Particle] = [
        ("chuu", "中"), ("zumi", "済み"), ("jiten", "時点"),
        ("tochuu", "途中")
    ].map { reading, text in
        Particle(
            reading: reading, text: text,
            trailingConnection: .suruNoun, minimumStemLength: 4
        )
    }

    private static let naAdjectiveExpressions: [Particle] = [
        ("nanode", "なので"), ("nanoni", "なのに"), ("demo", "でも"),
        ("sou", "そう"), ("souda", "そうだ"), ("sa", "さ")
    ].map { reading, text in
        Particle(
            reading: reading, text: text,
            trailingConnection: .naAdjectiveStem, minimumStemLength: 4
        )
    }

    /// The shortest stem a conjugating rule such as になる joins; shorter
    /// ones make words such as 田にし
    private static let minimumNominalLength = 3

    /// Every supplementary expression with its reading, for restoring the
    /// reading of a selected text
    static let supplementaryEndings: [(reading: String, text: String)] =
        (supplementaryExpressions + particlePairs).map { ($0.reading, $0.text) }

    /// What every form of each rule that follows a noun begins with, such
    /// as に of になる and にする
    private static let nominalRulePrefixes: Set<String> = Set(
        ConnectionRule.all.filter { $0.requiredForm == .nominal }.map { rule in
            rule.forms.values.reduce(rule.surface) {
                $0.commonPrefix(with: $1.surface)
            }
        }
    )

    /// The nouns a text may be made from by a supplementary expression or a
    /// rule that follows a noun, the longest first
    static func possibleNouns(of text: String) -> [String] {
        (1..<max(1, text.count)).reversed().filter { length in
            let rest = text.dropFirst(length)
            return supplementaryEndings.contains { rest == $0.text }
                || nominalRulePrefixes.contains { rest.hasPrefix($0) }
        }.map { String(text.prefix($0)) }
    }

    /// Longer readings first, with the combined expressions after the
    /// single ones
    private static let orderedParticles =
        particles.sorted { $0.reading.count > $1.reading.count }
        + topicExpressions.sorted { $0.reading.count > $1.reading.count }

    public static func candidates(
        for input: String,
        limit: Int = 16,
        adjectiveDictionary: JapaneseAdjectiveDictionary = .init(),
        exactCandidates: (String) -> [String]
    ) -> [String] {
        compositions(
            for: input,
            limit: limit,
            adjectiveDictionary: adjectiveDictionary,
            exactCandidates: exactCandidates
        ).map(\.text)
    }

    public static func compositions(
        for input: String,
        limit: Int = 16,
        adjectiveDictionary: JapaneseAdjectiveDictionary = .init(),
        verbConjugations: VerbConjugationDictionary = .init(),
        exactCandidates: (String) -> [String]
    ) -> [ParticleComposition] {
        guard limit > 0 else { return [] }
        let input = RomajiCanonicalizer.canonicalInput(from: input)
        guard input.count >= 4 else { return [] }

        var results: [ParticleComposition] = []
        var seen = Set<String>()

        func append(
            stem: String,
            particle: Particle,
            isSupplementary: Bool = false
        ) {
            guard stem.count >= particle.minimumStemLength else { return }
            let candidates = exactCandidates(stem)
            let orderedCandidates: [String]
            if particle.trailingConnection == .nounLikeByScript {
                var naAdjectives: [String] = []
                var otherCandidates: [String] = []
                for candidate in candidates {
                    if adjectiveDictionary.contains(
                        reading: stem,
                        surface: candidate,
                        class: .naAdjectiveStem
                    ) {
                        naAdjectives.append(candidate)
                    } else {
                        otherCandidates.append(candidate)
                    }
                }
                orderedCandidates = naAdjectives + otherCandidates
            } else {
                orderedCandidates = candidates
            }
            for candidate in orderedCandidates where !candidate.isEmpty
                && particle.trailingConnection.map({
                    allowsConnection(
                        candidate,
                        reading: stem,
                        rule: $0,
                        adjectiveDictionary: adjectiveDictionary,
                        verbConjugations: verbConjugations
                    )
                }) ?? true {
                let combined = candidate + particle.text
                if seen.insert(combined).inserted {
                    results.append(ParticleComposition(
                        text: combined,
                        base: candidate,
                        baseReading: stem,
                        isSupplementary: isSupplementary
                    ))
                }
                if results.count >= limit { return }
            }
        }

        func appendLeading(stem: String, particle: Particle) {
            guard stem.count >= 2,
                  let rule = particle.leadingConnection else { return }
            for candidate in exactCandidates(stem)
            where allowsConnection(
                candidate,
                reading: stem,
                rule: rule,
                adjectiveDictionary: adjectiveDictionary,
                verbConjugations: verbConjugations
            ) {
                let combined = particle.text + candidate
                if seen.insert(combined).inserted {
                    results.append(ParticleComposition(
                        text: combined,
                        base: candidate,
                        baseReading: stem
                    ))
                }
                if results.count >= limit { return }
            }
        }

        for particle in orderedParticles {
            guard results.count < limit else { break }
            if input.hasSuffix(particle.reading) {
                append(
                    stem: String(input.dropLast(particle.reading.count)),
                    particle: particle
                )
            }
        }
        for particle in orderedParticles where particle.leadingConnection != nil {
            guard results.count < limit else { break }
            if input.hasPrefix(particle.reading) {
                appendLeading(
                    stem: String(input.dropFirst(particle.reading.count)),
                    particle: particle
                )
            }
        }
        func appendSupplementary(_ particles: [Particle]) {
            for particle in particles {
                guard results.count < limit else { return }
                guard input.hasSuffix(particle.reading) else { continue }
                var stem = input.dropLast(particle.reading.count)
                // The mark that keeps ん apart from 以外 and 用
                if stem.last == "'" { stem = stem.dropLast() }
                append(
                    stem: String(stem),
                    particle: particle,
                    isSupplementary: true
                )
            }
        }
        appendSupplementary(supplementaryExpressions)
        guard results.count < limit else { return results }
        let nominals = nominalMatches(
            for: input,
            adjectiveDictionary: adjectiveDictionary,
            exactCandidates: exactCandidates
        )
        func appendNominals(extended: Bool) {
            for (expression, word) in nominals
            where (expression.tier(after: word) == .extended) == extended {
                guard results.count < limit else { return }
                let text = word.surface + expression.surfaceSuffix
                guard seen.insert(text).inserted else { continue }
                results.append(ParticleComposition(
                    text: text,
                    base: word.base.surface,
                    baseReading: word.base.reading,
                    isSupplementary: true
                ))
            }
        }
        // The extended ones take only the places the others leave
        appendNominals(extended: false)
        appendNominals(extended: true)
        appendSupplementary(particlePairs)
        return results
    }

    /// Nouns and na-adjective stems followed by the rules that conjugate,
    /// such as 便利になった, found by the search verbs and adjectives use
    private static func nominalMatches(
        for input: String,
        adjectiveDictionary: JapaneseAdjectiveDictionary,
        exactCandidates: (String) -> [String]
    ) -> [(
        expression: FollowingExpression,
        word: ConnectedForm<CandidateBaseWord>
    )] {
        withoutActuallyEscaping(exactCandidates) { lookup in
            var search = ConnectionSearch<CandidateBaseWord> { reading, form in
                guard form == .nominal,
                      reading.count >= minimumNominalLength else { return [] }
                var naAdjectives: [ConnectedForm<CandidateBaseWord>] = []
                var nouns: [ConnectedForm<CandidateBaseWord>] = []
                for surface in lookup(reading) {
                    let isNaAdjective = adjectiveDictionary.contains(
                        reading: reading,
                        surface: surface,
                        class: .naAdjectiveStem
                    )
                    guard isNaAdjective || allowsConnection(
                        surface,
                        reading: reading,
                        rule: .nounPhraseByScript,
                        adjectiveDictionary: adjectiveDictionary,
                        verbConjugations: .init()
                    ) else { continue }
                    let word = ConnectedForm(
                        surface: surface,
                        wordClass: .nominal,
                        cost: 0,
                        classCost: 0,
                        base: CandidateBaseWord(
                            reading: reading, surface: surface
                        ),
                        steps: [isNaAdjective ? .naAdjective : .noun],
                        isDictionaryVerb: false,
                        stage: 0,
                        tier: .basic
                    )
                    if isNaAdjective {
                        naAdjectives.append(word)
                    } else {
                        nouns.append(word)
                    }
                }
                return naAdjectives + nouns
            }
            return search.matches(for: input)
        }
    }

    private static func allowsConnection(
        _ candidate: String,
        reading: String,
        rule: WordCondition,
        adjectiveDictionary: JapaneseAdjectiveDictionary,
        verbConjugations: VerbConjugationDictionary
    ) -> Bool {
        guard !candidate.isEmpty else { return false }
        let nounLike = candidate.allSatisfy {
            isKanji($0) || isKatakana($0)
        }
        switch rule {
        case .nounLikeByScript:
            return nounLike || adjectiveDictionary.contains(
                reading: reading,
                surface: candidate,
                class: .naAdjectiveStem
            )
        case .copulaStemByScript:
            return nounLike || isIAdjectiveLike(candidate)
        case .nounPhraseByScript:
            return nounLike && !adjectiveDictionary.containsAny(
                reading: reading,
                surface: candidate
            )
        case .naAdjectiveStem:
            return adjectiveDictionary.contains(
                reading: reading,
                surface: candidate,
                class: .naAdjectiveStem
            )
        case .iAdjective:
            return adjectiveDictionary.contains(
                reading: reading,
                surface: candidate,
                class: .iAdjective
            )
        case .suruNoun:
            return nounLike && verbConjugations.allows(
                reading: reading + "suru",
                surface: candidate + "する",
                classes: [.suru]
            )
        }
    }

    /// Written with a kanji stem and kana inflection ending in い, as 美しい
    /// and 高い are; a verb never ends in い
    private static func isIAdjectiveLike(_ candidate: String) -> Bool {
        guard candidate.last == "い",
              let first = candidate.first, isKanji(first) else {
            return false
        }
        return candidate.dropFirst().allSatisfy {
            isKanji($0) || isHiragana($0)
        }
    }

    private static func isHiragana(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy {
            (0x3041...0x309f).contains($0.value)
        }
    }

    private static func isKanji(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy {
            (0x3400...0x4dbf).contains($0.value)
                || (0x4e00...0x9fff).contains($0.value)
                || (0xf900...0xfaff).contains($0.value)
                || (0x20000...0x2fa1f).contains($0.value)
        }
    }

    private static func isKatakana(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy {
            (0x30a1...0x30fa).contains($0.value)
                || (0x30fd...0x30ff).contains($0.value)
                || (0x31f0...0x31ff).contains($0.value)
                || (0xff66...0xff9d).contains($0.value)
                || $0.value == 0x30fc
        }
    }

    public static func generatedOnlyCandidates(
        generated: [String],
        exactDictionaryCandidates: [String]
    ) -> Set<String> {
        Set(generated).subtracting(exactDictionaryCandidates)
    }
}
