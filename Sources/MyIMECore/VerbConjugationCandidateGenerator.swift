/// Verb classes from the Mozc base forms in `mozc-verb-classes.tsv`
public enum VerbConjugationClass: String, Sendable {
    case godan
    case godanIku = "godan-iku"
    case ichidan
    case suru
    case zuru
    case kuru
}

public enum VerbConjugationForm: Sendable, CaseIterable, Hashable {
    /// 連用形 such as 知り in 知りたい
    case continuative
    /// テ形 such as 分かって in 分かっている
    case te
    /// タ形 such as 分かった
    case past
    /// 未然形 such as 分から in 分からない
    case negative
    /// 仮定形 such as 分かれ in 分かれば
    case conditional
    /// 終止形 such as 分かる in 分かるので
    case terminal
    /// 意向形 such as 分かろう, 食べよう, and 検討しよう
    case volitional
    /// 終止形 before べき, where する keeps its classical す as in すべき
    case beforeBeki
    /// 未然形 before ず, where する takes せ as in せず rather than しない
    case beforeZu
    /// 連用形 before ます, which differs only in くださいます
    case beforeMasu
    /// 命令形 such as 書け, 食べろ, 検討しろ, and 来い
    case imperative
}

public struct VerbConjugationDictionary: Sendable {
    public struct Entry: Equatable, Sendable {
        public let reading: String
        public let surface: String
        public let conjugationClass: VerbConjugationClass
        /// Mozc cost of the base form; lower is more common
        public let cost: Int
    }

    private var entriesByReading: [String: [Entry]]

    public init(text: String = "") {
        var entries: [String: [Entry]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let columns = line.split(separator: "\t")
            guard columns.count == 4,
                  let conjugationClass = VerbConjugationClass(
                    rawValue: String(columns[2])
                  ),
                  let cost = Int(columns[3]) else { continue }
            let reading = String(columns[0])
            entries[reading, default: []].append(Entry(
                reading: reading,
                surface: String(columns[1]),
                conjugationClass: conjugationClass,
                cost: cost
            ))
        }
        entriesByReading = entries
    }

    public func entries(for reading: String) -> [Entry] {
        entriesByReading[reading] ?? []
    }

    /// Every entry, in no particular order
    var allEntries: [Entry] {
        entriesByReading.values.flatMap { $0 }
    }

    /// Adds the suru verbs a dictionary lists as a word followed by する,
    /// such as `kentousuru` 検討する, which the Mozc verb table leaves out
    /// because Mozc keeps them as nouns
    public func addingSuruVerbs(
        from dictionaryEntries: [DictionaryEntry],
        cost: Int = 3000
    ) -> VerbConjugationDictionary {
        var result = self
        for entry in dictionaryEntries
        where entry.input.hasSuffix("suru") && entry.input.count > 4 {
            for candidate in entry.candidates
            where candidate.hasSuffix("する") && candidate.count > 2 {
                guard !result.entries(for: entry.input).contains(where: {
                    $0.surface == candidate
                }) else { continue }
                result.entriesByReading[entry.input, default: []].append(Entry(
                    reading: entry.input,
                    surface: candidate,
                    conjugationClass: .suru,
                    cost: cost
                ))
            }
        }
        return result
    }

    /// Whether the Mozc verb table contains this reading, surface, and class
    public func allows(
        reading: String,
        surface: String,
        classes: Set<VerbConjugationClass>
    ) -> Bool {
        entries(for: reading).contains {
            $0.surface == surface
                && classes.contains($0.conjugationClass)
        }
    }
}

/// Converts readings such as `wakatteiru` by splitting a following
/// expression, reversing the verb form to its base reading, and keeping only
/// base forms whose dictionary class produces the same form
///
/// Verbs written in plain kana are left to the automatic kana candidates
public struct VerbConjugationCandidateGenerator: Sendable {
    private struct CompoundVerb: Sendable {
        let entry: VerbConjugationDictionary.Entry
        let base: InflectionBaseIdentity
        let tier: CandidateTier
        let takesVoice: Bool
    }

    /// The ichidan verb such as 呼ばれる with the dictionary verb it is made
    /// from
    private struct DerivedVerb {
        let source: VerbConjugationDictionary.Entry
        let entry: VerbConjugationDictionary.Entry
        let voice: DerivedVoice
    }

    private typealias Form = ConnectedForm<InflectionBaseIdentity>

    private static let maximumBareContinuativeCandidates = 1

    /// Mozc costs of everyday verbs such as 行く and 書く stay below this,
    /// while 脱す and 議す, whose 意向形 read like 脱走 and 偽装, do not
    static let commonVerbCost = 4500

    /// The place of words joined after a テ形 among candidates of the same
    /// cost, between derived verbs and compounds
    static let auxiliaryStage = 2

    /// Verbs of one reading within this cost of the most common one join
    /// compounds such as 書き込む and 描き込む
    private static let compoundHeadCostRange = 1000

    private static let voiceReverseRules: [VoiceReverseRule] = {
        var rules: [VoiceReverseRule] = []
        func appendRules(
            conjugationClass: VerbConjugationClass,
            derivedStem: String,
            baseEnding: String
        ) {
            rules.append(VoiceReverseRule(
                .causativePassive,
                derivedStem + "serareru",
                baseEnding,
                conjugationClass
            ))
            rules.append(VoiceReverseRule(
                .causative,
                derivedStem + "seru",
                baseEnding,
                conjugationClass
            ))
            rules.append(VoiceReverseRule(
                .passive,
                derivedStem + "reru",
                baseEnding,
                conjugationClass
            ))
        }
        for row in GodanRow.rows {
            appendRules(
                conjugationClass: .godan,
                derivedStem: row.negative.0,
                baseEnding: row.reading
            )
            rules.append(VoiceReverseRule(
                .potential,
                row.conditional.0 + "ru",
                row.reading,
                .godan
            ))
        }
        appendRules(
            conjugationClass: .godanIku,
            derivedStem: GodanRow.iku.negative.0,
            baseEnding: GodanRow.iku.reading
        )
        rules.append(VoiceReverseRule(
            .potential,
            GodanRow.iku.conditional.0 + "ru",
            GodanRow.iku.reading,
            .godanIku
        ))
        // 呼ばされる is the short 呼ばせられる; す verbs keep the long form
        let shortCausativeRows = GodanRow.rows.map { ($0, VerbConjugationClass.godan) }
            + [(GodanRow.iku, .godanIku)]
        for (row, conjugationClass) in shortCausativeRows
        where row.reading != "su" {
            rules.append(VoiceReverseRule(
                .shortCausativePassive,
                row.negative.0 + "sareru",
                row.reading,
                conjugationClass
            ))
        }
        rules.append(contentsOf: [
            VoiceReverseRule(.causativePassive, "saserareru", "ru", .ichidan),
            VoiceReverseRule(.causative, "saseru", "ru", .ichidan),
            VoiceReverseRule(.passive, "rareru", "ru", .ichidan),
            VoiceReverseRule(.causativePassive, "saserareru", "suru", .suru),
            VoiceReverseRule(.causative, "saseru", "suru", .suru),
            VoiceReverseRule(.passive, "sareru", "suru", .suru),
            VoiceReverseRule(.potential, "dekiru", "suru", .suru),
            VoiceReverseRule(.causativePassive, "jisaserareru", "zuru", .zuru),
            VoiceReverseRule(.causative, "jisaseru", "zuru", .zuru),
            VoiceReverseRule(.passive, "jirareru", "zuru", .zuru),
            VoiceReverseRule(.causativePassive, "kosaserareru", "kuru", .kuru),
            VoiceReverseRule(.causative, "kosaseru", "kuru", .kuru),
            VoiceReverseRule(.passive, "korareru", "kuru", .kuru)
        ])
        return rules
    }()

    private let dictionary: VerbConjugationDictionary

    public init(dictionary: VerbConjugationDictionary) {
        self.dictionary = dictionary
    }

    public func candidates(for input: String) -> [String] {
        generatedCandidates(for: input).map(\.text)
    }

    public func generatedCandidates(
        for input: String
    ) -> [GeneratedInflectionCandidate] {
        let groups = candidateGroups(for: input)
        return groups.verbs + groups.adjectives + groups.supplementary
            + groups.extended
    }

    /// The candidates as `verbs`, and those that conjugate as an i-adjective
    /// after the verb, such as 読みやすい and 読んでほしい, as `adjectives`,
    /// which follow the dictionary adjectives of the same reading; those of
    /// supplementary rules and expressions are `supplementary`, which follow
    /// every other candidate, and those of extended ones are `extended`,
    /// which follow these too. A text already in an earlier group is not
    /// repeated in a later one, so its base verb stays the only one
    func candidateGroups(
        for input: String
    ) -> (
        verbs: [GeneratedInflectionCandidate],
        adjectives: [GeneratedInflectionCandidate],
        supplementary: [GeneratedInflectionCandidate],
        extended: [GeneratedInflectionCandidate]
    ) {
        struct Record {
            var cost: Int
            var stage: Int
            let order: Int
            var bases: Set<InflectionBaseIdentity>
            var isAdjectival: Bool
        }
        let reading = RomajiCanonicalizer.canonicalInput(from: input)
        func record(
            _ text: String,
            _ word: Form,
            isAdjectival: Bool,
            in records: inout [String: Record]
        ) {
            guard var existing = records[text] else {
                records[text] = Record(
                    cost: word.cost,
                    stage: word.stage,
                    order: records.count,
                    bases: [word.base],
                    isAdjectival: isAdjectival
                )
                return
            }
            existing.cost = min(existing.cost, word.cost)
            existing.stage = min(existing.stage, word.stage)
            existing.bases.insert(word.base)
            existing.isAdjectival = existing.isAdjectival && isAdjectival
            records[text] = existing
        }
        var records: [CandidateTier: [String: Record]] = [:]
        var bareContinuatives: [CandidateTier: [Form]] = [:]
        var search = ConnectionSearch(roots: verbForms)
        for (expression, word) in search.matches(for: reading) {
            let tier = expression.tier(after: word)
            if expression.isBareContinuative && !word.isDictionaryVerb {
                bareContinuatives[tier, default: []].append(word)
                continue
            }
            record(
                word.surface + expression.surfaceSuffix,
                word,
                isAdjectival: tier == .basic
                    && Self.isAdjectival(word, before: expression),
                in: &records[tier, default: [:]]
            )
        }
        // A bare stem such as つかれ fits many verbs, so only the most
        // common ones are offered
        func mostCommon(_ words: [Form]) -> ArraySlice<Form> {
            words
                .sorted { ($0.cost, $0.stage) < ($1.cost, $1.stage) }
                .prefix(Self.maximumBareContinuativeCandidates)
        }
        for tier in CandidateTier.allCases {
            for word in mostCommon(bareContinuatives[tier] ?? []) {
                record(
                    word.surface,
                    word,
                    isAdjectival: tier == .basic
                        && !Self.adjectivalSteps.isDisjoint(with: word.steps),
                    in: &records[tier, default: [:]]
                )
            }
        }
        let basic = records[.basic] ?? [:]
        let supplementary = (records[.supplementary] ?? [:]).filter {
            basic[$0.key] == nil
        }
        let extended = (records[.extended] ?? [:]).filter {
            basic[$0.key] == nil && supplementary[$0.key] == nil
        }
        func candidates(
            _ records: [String: Record]
        ) -> [GeneratedInflectionCandidate] {
            records.sorted {
                ($0.value.cost, $0.value.stage, $0.value.order)
                    < ($1.value.cost, $1.value.stage, $1.value.order)
            }.map { item in
                GeneratedInflectionCandidate(
                    text: item.key,
                    bases: item.value.bases.sorted {
                        $0.historyKey < $1.historyKey
                    }
                )
            }
        }
        return (
            candidates(basic.filter { !$0.value.isAdjectival }),
            candidates(basic.filter { $0.value.isAdjectival }),
            candidates(supplementary),
            candidates(extended)
        )
    }

    private static let adjectivalSteps: Set<ConnectionStep> = [.ease, .request]

    /// Whether the candidate gives way to the dictionary adjectives of the
    /// same reading, as 居たくても does to 痛くても; the plain forms of たい
    /// and ない stay with the verbs
    private static func isAdjectival(
        _ word: Form,
        before expression: FollowingExpression
    ) -> Bool {
        if !adjectivalSteps.isDisjoint(with: word.steps) { return true }
        let negatesDesire = zip(word.steps, word.steps.dropFirst()).contains {
            $0 == .desire && $1 == .negation
        }
        guard case let .adjective(form) = expression.requiredForm else {
            // 居たくなくなった beside 痛くなくなった
            return negatesDesire
        }
        if ["mo", "ra"].contains(expression.readingSuffix) { return true }
        return negatesDesire && form != .terminal && form != .past
    }

    private static func baseIdentity(
        for entry: VerbConjugationDictionary.Entry
    ) -> InflectionBaseIdentity {
        InflectionBaseIdentity(
            kind: .verb,
            reading: entry.reading,
            surface: entry.surface,
            inflectionType: entry.conjugationClass.rawValue
        )
    }

    /// Potential forms are made from common godan verbs written with
    /// kanji only; rare variants such as 歸る and kana verbs such as いう are
    /// left out, as the automatic kana covers the latter. A word taking する
    /// becomes 検討できる whatever its cost; the bare する and verbs of one
    /// letter such as 愛する, whose potential is 愛せる, do not
    private static func allowsDerivation(
        _ entry: VerbConjugationDictionary.Entry,
        rule: VoiceReverseRule
    ) -> Bool {
        guard rule.voice == .potential else { return true }
        if entry.conjugationClass == .suru {
            return entry.surface.count > 3
        }
        return entry.cost < commonVerbCost && !isWrittenInKana(entry)
    }

    /// Written without kanji, as いう, つかう, and ウケる are
    private static func isWrittenInKana(
        _ entry: VerbConjugationDictionary.Entry
    ) -> Bool {
        !entry.surface.unicodeScalars.contains {
            (0x3400...0x9fff).contains($0.value)
                || (0xf900...0xfaff).contains($0.value)
                || (0x20000...0x2fa1f).contains($0.value)
        }
    }

    /// Compound verbs such as し終わる whose conjugated form is
    /// `formReading`: the joined verb is read off the end of the compound's
    /// base form, and the rest must be the 連用形 of a verb in the table
    private func compoundVerbs(
        forming formReading: String,
        as form: VerbConjugationForm
    ) -> [CompoundVerb] {
        var compounds: [CompoundVerb] = []
        for compoundReading in Self.baseReadings(
            forming: formReading,
            as: form
        ) {
            for rule in CompoundVerbRule.all
            where compoundReading.hasSuffix(rule.reading) {
                if rule.isSupplementary,
                   dictionary.entries(for: compoundReading).contains(where: {
                       $0.surface.hasSuffix(rule.surface)
                   }) {
                    continue
                }
                let headContinuative = String(
                    compoundReading.dropLast(rule.reading.count)
                )
                // A single letter such as the い of 居切る is too short to
                // tell a verb from part of another word
                guard headContinuative.count >= 2 else { continue }
                var heads: [(
                    entry: VerbConjugationDictionary.Entry,
                    continuative: (reading: String, surface: String)
                )] = []
                for headReading in Self.baseReadings(
                    forming: headContinuative,
                    as: CompoundVerbRule.requiredForm
                ) {
                    for head in dictionary.entries(for: headReading)
                    where Self.allowsCompound(head, rule: rule) {
                        guard let continuative = Self.conjugate(
                            head,
                            to: CompoundVerbRule.requiredForm
                        ), continuative.reading == headContinuative else {
                            continue
                        }
                        heads.append((head, continuative))
                    }
                }
                // Other kanji for the same reading, such as 観る beside 見る,
                // give 観切る; only verbs about as common as the most common
                // one stand for the reading, which keeps 描き込む by 書き込む
                let cheapest = heads.map(\.entry.cost).min() ?? 0
                for head in heads
                where head.entry.cost <= cheapest + Self.compoundHeadCostRange {
                    compounds.append(CompoundVerb(
                        entry: VerbConjugationDictionary.Entry(
                            reading: head.continuative.reading + rule.reading,
                            surface: head.continuative.surface + rule.surface,
                            conjugationClass: rule.conjugationClass,
                            cost: head.entry.cost + rule.costPenalty
                        ),
                        base: Self.baseIdentity(for: head.entry),
                        tier: rule.isSupplementary ? .supplementary : .basic,
                        takesVoice: rule.takesVoice
                    ))
                }
                compounds += compoundsOfDerivedVerbs(
                    forming: headContinuative, rule: rule
                )
            }
        }
        return compounds
    }

    /// Compounds such as 読ませ続ける, whose first verb is a 受身 or 使役
    /// that the rule takes
    private func compoundsOfDerivedVerbs(
        forming headContinuative: String,
        rule: CompoundVerbRule
    ) -> [CompoundVerb] {
        guard rule.derivedHeads != .none else { return [] }
        let heads = derivedVerbs(
            forming: headContinuative,
            as: CompoundVerbRule.requiredForm
        ).filter {
            $0.voice.allowsCompound(rule.derivedHeads)
                && Self.allowsCompound($0.source, rule: rule)
        }
        let cheapest = heads.map(\.source.cost).min() ?? 0
        return heads.compactMap { head in
            guard head.source.cost <= cheapest + Self.compoundHeadCostRange,
                  let continuative = Self.conjugate(
                      head.entry, to: CompoundVerbRule.requiredForm
                  ) else { return nil }
            return CompoundVerb(
                entry: VerbConjugationDictionary.Entry(
                    reading: continuative.reading + rule.reading,
                    surface: continuative.surface + rule.surface,
                    conjugationClass: rule.conjugationClass,
                    cost: head.source.cost + rule.costPenalty
                ),
                base: Self.baseIdentity(for: head.source),
                tier: .extended,
                takesVoice: false
            )
        }
    }

    /// The 受身, 使役, and 可能 of dictionary verbs whose given form has the
    /// given reading; each is an ichidan verb, so it takes the same
    /// expressions after the same ichidan forms
    private func derivedVerbs(
        forming formReading: String,
        as form: VerbConjugationForm
    ) -> [DerivedVerb] {
        let formEnding = Self.nonGodanEnding(.ichidan, form).reading
        guard formReading.hasSuffix(formEnding) else { return [] }
        let derivedReading = String(
            formReading.dropLast(formEnding.count)
        ) + "ru"
        var result: [DerivedVerb] = []
        for rule in Self.voiceReverseRules
        where derivedReading.hasSuffix(rule.derivedEnding) {
            let baseReading = String(
                derivedReading.dropLast(rule.derivedEnding.count)
            ) + rule.baseEnding
            for source in dictionary.entries(for: baseReading)
            where source.conjugationClass == rule.conjugationClass
                && Self.allowsDerivation(source, rule: rule) {
                guard let entry = Self.derive(source, as: rule.voice),
                      entry.reading == derivedReading else { continue }
                result.append(DerivedVerb(
                    source: source, entry: entry, voice: rule.voice
                ))
            }
        }
        return result
    }

    /// Direct, derived, and continuative-compound verbs that produce one
    /// requested form; the rules joined after them are read off by
    /// `ConnectionSearch`
    private func verbForms(
        forming formReading: String,
        as connectableForm: ConnectableForm
    ) -> [Form] {
        guard case let .verb(form) = connectableForm else { return [] }
        var forms: [Form] = []
        for baseReading in Self.baseReadings(forming: formReading, as: form) {
            let kanaReading = RomajiConverter().hiragana(from: baseReading)
            for entry in dictionary.entries(for: baseReading)
            where entry.surface != kanaReading {
                guard let conjugated = Self.conjugate(entry, to: form),
                      conjugated.reading == formReading else { continue }
                forms.append(ConnectedForm(
                    surface: conjugated.surface,
                    wordClass: .verb(entry.conjugationClass),
                    cost: entry.cost,
                    classCost: entry.cost,
                    base: Self.baseIdentity(for: entry),
                    steps: [.verb],
                    isDictionaryVerb: true,
                    stage: 0,
                    tier: .basic
                ))
            }
        }

        for derived in derivedVerbs(forming: formReading, as: form) {
            guard let conjugated = Self.conjugate(derived.entry, to: form),
                  conjugated.reading == formReading else { continue }
            // A potential form such as 買える reads like the ichidan verb
            // 変える, whose own forms stay ahead of it; the conditions of an
            // expression look at the base verb
            let source = derived.source
            let isPotential = derived.voice == .potential
            forms.append(ConnectedForm(
                surface: conjugated.surface,
                wordClass: .verb(derived.entry.conjugationClass),
                cost: isPotential
                    ? source.cost + Self.commonVerbCost
                    : source.cost,
                classCost: source.cost,
                base: Self.baseIdentity(for: source),
                steps: [isPotential ? .potentialVerb : .verb],
                isDictionaryVerb: false,
                stage: 1,
                tier: isPotential && source.conjugationClass == .suru
                    ? .extended : .basic,
                voicedClass: isPotential ? nil : source.conjugationClass
            ))
        }

        // Compounds such as し終わる conjugate as the verb joined last
        for compound in compoundVerbs(forming: formReading, as: form) {
            guard let conjugated = Self.conjugate(compound.entry, to: form),
                  conjugated.reading == formReading else { continue }
            forms.append(ConnectedForm(
                surface: conjugated.surface,
                wordClass: .verb(compound.entry.conjugationClass),
                cost: compound.entry.cost,
                classCost: compound.entry.cost,
                base: compound.base,
                steps: [.verb],
                isDictionaryVerb: false,
                stage: 3,
                tier: compound.tier,
                takesVoice: compound.takesVoice
            ))
        }
        return forms
    }

    /// Kana verbs are left to the automatic kana, except する, which gives
    /// し終わる and し続ける
    private static func allowsCompound(
        _ head: VerbConjugationDictionary.Entry,
        rule: CompoundVerbRule
    ) -> Bool {
        let allowsKana = head.conjugationClass == .suru && rule.followsSuru
        return (!isWrittenInKana(head) || allowsKana)
            && (!rule.commonHeadsOnly || head.cost < commonVerbCost)
            && (rule.heads?.contains(head.surface) ?? true)
    }

    /// The ichidan verb such as 呼ばれる derived from `entry`
    private static func derive(
        _ entry: VerbConjugationDictionary.Entry,
        as voice: DerivedVoice
    ) -> VerbConjugationDictionary.Entry? {
        let stem: (reading: String, surface: String)
        let suffix: (reading: String, surface: String)?
        switch entry.conjugationClass {
        case .godan, .godanIku:
            guard let value = conjugate(
                entry,
                to: voice == .potential ? .conditional : .negative
            ) else {
                return nil
            }
            stem = value
            if voice == .potential {
                suffix = ("ru", "る")
            } else {
                // The reading of 待つ also ends in su, so the kana decides
                suffix = entry.surface.hasSuffix("す")
                    ? voice.godanSuffixAfterSu
                    : voice.godanSuffix
            }
        case .ichidan, .zuru:
            guard let value = conjugate(entry, to: .continuative) else {
                return nil
            }
            stem = value
            suffix = voice.nonGodanSuffix
        case .suru:
            guard let value = replacingEnding(
                of: entry,
                reading: "suru",
                kana: "する",
                with: voice == .potential ? ("", "") : ("sa", "さ")
            ) else { return nil }
            stem = value
            suffix = voice.suruSuffix
        case .kuru:
            guard let value = conjugate(entry, to: .negative) else {
                return nil
            }
            stem = value
            suffix = voice.nonGodanSuffix
        }
        guard let suffix else { return nil }
        return VerbConjugationDictionary.Entry(
            reading: stem.reading + suffix.reading,
            surface: stem.surface + suffix.surface,
            conjugationClass: .ichidan,
            cost: entry.cost
        )
    }

    static func conjugate(
        _ entry: VerbConjugationDictionary.Entry,
        to form: VerbConjugationForm
    ) -> (reading: String, surface: String)? {
        switch entry.conjugationClass {
        case .godan, .godanIku:
            guard let row = GodanRow.rows.first(where: {
                entry.reading.hasSuffix($0.reading)
                    && entry.surface.hasSuffix($0.kana)
            }) else { return nil }
            let ending = entry.conjugationClass == .godanIku
                ? GodanRow.iku.ending(for: form)
                : row.ending(for: form)
            return (
                String(entry.reading.dropLast(row.reading.count))
                    + ending.reading,
                String(entry.surface.dropLast(row.kana.count)) + ending.kana
            )
        case .ichidan, .suru, .zuru:
            let baseEnding = nonGodanEnding(entry.conjugationClass, .terminal)
            return replacingEnding(
                of: entry,
                reading: baseEnding.reading,
                kana: baseEnding.kana,
                with: nonGodanEnding(entry.conjugationClass, form)
            )
        case .kuru:
            let kana = entry.surface.hasSuffix("来る") ? "来る" : "くる"
            let ending = nonGodanEnding(.kuru, form)
            return replacingEnding(
                of: entry,
                reading: "kuru",
                kana: kana,
                with: (
                    ending.reading,
                    kana == "来る"
                        ? "来" + ending.kana.dropFirst()
                        : ending.kana
                )
            )
        }
    }

    /// The part of a base form that its conjugated forms keep, such as 演
    /// and `ya` of 演る; the 来 of 来る is left out, as its reading changes
    /// with the form
    static func stem(
        of entry: VerbConjugationDictionary.Entry
    ) -> (reading: String, surface: String)? {
        switch entry.conjugationClass {
        case .godan, .godanIku:
            guard let row = GodanRow.rows.first(where: {
                entry.reading.hasSuffix($0.reading)
                    && entry.surface.hasSuffix($0.kana)
            }) else { return nil }
            return (
                String(entry.reading.dropLast(row.reading.count)),
                String(entry.surface.dropLast(row.kana.count))
            )
        case .ichidan, .suru, .zuru:
            let ending = nonGodanEnding(entry.conjugationClass, .terminal)
            return replacingEnding(
                of: entry,
                reading: ending.reading,
                kana: ending.kana,
                with: ("", "")
            )
        case .kuru:
            return replacingEnding(
                of: entry,
                reading: "kuru",
                kana: entry.surface.hasSuffix("来る") ? "来る" : "くる",
                with: ("", "")
            )
        }
    }

    /// The readings 来 takes in the forms of 来る: `ki`, `ko`, and `ku`
    static let kuruKanjiReadings: [String] = {
        var result: [String] = []
        for form in VerbConjugationForm.allCases {
            let reading = String(nonGodanEnding(.kuru, form).reading.prefix(2))
            if !result.contains(reading) { result.append(reading) }
        }
        return result
    }()

    /// Forms of the verb classes other than 五段, written in kana
    private static func nonGodanEnding(
        _ conjugationClass: VerbConjugationClass,
        _ form: VerbConjugationForm
    ) -> (reading: String, kana: String) {
        let endings: [VerbConjugationForm: (String, String)]
        switch conjugationClass {
        case .godan, .godanIku, .ichidan:
            endings = [
                .continuative: ("", ""), .negative: ("", ""),
                .te: ("te", "て"), .past: ("ta", "た"),
                .conditional: ("re", "れ"), .terminal: ("ru", "る"),
                .volitional: ("you", "よう"), .beforeBeki: ("ru", "る"),
                .beforeZu: ("", ""), .beforeMasu: ("", ""),
                .imperative: ("ro", "ろ")
            ]
        case .suru:
            endings = [
                .continuative: ("shi", "し"), .negative: ("shi", "し"),
                .te: ("shite", "して"), .past: ("shita", "した"),
                .conditional: ("sure", "すれ"), .terminal: ("suru", "する"),
                .volitional: ("shiyou", "しよう"), .beforeBeki: ("su", "す"),
                .beforeZu: ("se", "せ"), .beforeMasu: ("shi", "し"),
                .imperative: ("shiro", "しろ")
            ]
        case .zuru:
            endings = [
                .continuative: ("ji", "じ"), .negative: ("ji", "じ"),
                .te: ("jite", "じて"), .past: ("jita", "じた"),
                .conditional: ("zure", "ずれ"), .terminal: ("zuru", "ずる"),
                .volitional: ("jiyou", "じよう"), .beforeBeki: ("zuru", "ずる"),
                .beforeZu: ("ze", "ぜ"), .beforeMasu: ("ji", "じ"),
                .imperative: ("jiro", "じろ")
            ]
        case .kuru:
            endings = [
                .continuative: ("ki", "き"), .negative: ("ko", "こ"),
                .te: ("kite", "きて"), .past: ("kita", "きた"),
                .conditional: ("kure", "くれ"), .terminal: ("kuru", "くる"),
                .volitional: ("koyou", "こよう"), .beforeBeki: ("kuru", "くる"),
                .beforeZu: ("ko", "こ"), .beforeMasu: ("ki", "き"),
                .imperative: ("koi", "こい")
            ]
        }
        return endings[form]!
    }

    private static func replacingEnding(
        of entry: VerbConjugationDictionary.Entry,
        reading: String,
        kana: String,
        with ending: (reading: String, kana: String)
    ) -> (reading: String, surface: String)? {
        guard entry.reading.hasSuffix(reading),
              entry.surface.hasSuffix(kana) else { return nil }
        return (
            String(entry.reading.dropLast(reading.count)) + ending.reading,
            String(entry.surface.dropLast(kana.count)) + ending.kana
        )
    }

    private enum DerivedVoice: Sendable {
        case potential
        case passive
        case causative
        case causativePassive
        /// 呼ばされる, the short 使役受身 of 五段 verbs
        case shortCausativePassive

        var godanSuffix: (reading: String, surface: String)? {
            switch self {
            case .potential: nil
            case .passive: ("reru", "れる")
            case .causative: ("seru", "せる")
            case .causativePassive: ("serareru", "せられる")
            case .shortCausativePassive: ("sareru", "される")
            }
        }

        /// 話さされる is not used; 話させられる is the only form
        var godanSuffixAfterSu: (reading: String, surface: String)? {
            self == .shortCausativePassive ? nil : godanSuffix
        }

        var nonGodanSuffix: (reading: String, surface: String)? {
            switch self {
            case .potential: nil
            case .passive: ("rareru", "られる")
            case .causative: ("saseru", "させる")
            case .causativePassive: ("saserareru", "させられる")
            case .shortCausativePassive: nil
            }
        }

        func allowsCompound(_ heads: CompoundVerbRule.DerivedHeads) -> Bool {
            switch self {
            case .potential: false
            case .passive: heads == .all
            case .causative, .causativePassive, .shortCausativePassive:
                heads != .none
            }
        }

        /// 検討できる drops する, while the others follow the さ of する
        var suruSuffix: (reading: String, surface: String)? {
            switch self {
            case .potential: ("dekiru", "できる")
            case .passive: ("reru", "れる")
            case .causative: ("seru", "せる")
            case .causativePassive: ("serareru", "せられる")
            case .shortCausativePassive: nil
            }
        }
    }

    private struct VoiceReverseRule: Sendable {
        let voice: DerivedVoice
        let derivedEnding: String
        let baseEnding: String
        let conjugationClass: VerbConjugationClass

        init(
            _ voice: DerivedVoice,
            _ derivedEnding: String,
            _ baseEnding: String,
            _ conjugationClass: VerbConjugationClass
        ) {
            self.voice = voice
            self.derivedEnding = derivedEnding
            self.baseEnding = baseEnding
            self.conjugationClass = conjugationClass
        }
    }

    /// Base readings that may produce `formReading`; the dictionary lookup
    /// and forward conjugation decide which of them are real verbs
    private static func baseReadings(
        forming formReading: String,
        as form: VerbConjugationForm
    ) -> [String] {
        var result: [String] = []
        func append(_ stem: Substring, _ ending: String) {
            let base = String(stem) + ending
            if !result.contains(base) { result.append(base) }
        }
        for row in GodanRow.rows + [GodanRow.iku] {
            let ending = row.ending(for: form).reading
            if formReading.hasSuffix(ending) {
                append(formReading.dropLast(ending.count), row.reading)
            }
        }
        for conjugationClass in [
            VerbConjugationClass.ichidan, .suru, .zuru, .kuru
        ] {
            let ending = nonGodanEnding(conjugationClass, form).reading
            let base = nonGodanEnding(conjugationClass, .terminal).reading
            if formReading.hasSuffix(ending) {
                append(formReading.dropLast(ending.count), base)
            }
        }
        return result
    }
}

private struct GodanRow: Sendable {
    let reading: String
    let kana: String
    let continuative: (String, String)
    let negative: (String, String)
    let te: (String, String)
    let past: (String, String)
    let conditional: (String, String)
    let volitional: (String, String)

    func ending(
        for form: VerbConjugationForm
    ) -> (reading: String, kana: String) {
        switch form {
        case .continuative, .beforeMasu: continuative
        case .negative, .beforeZu: negative
        case .te: te
        case .past: past
        case .conditional, .imperative: conditional
        case .terminal, .beforeBeki: (reading, kana)
        case .volitional: volitional
        }
    }

    static let rows: [GodanRow] = [
        GodanRow(reading: "tsu", kana: "つ", continuative: ("chi", "ち"),
                 negative: ("ta", "た"), te: ("tte", "って"), past: ("tta", "った"),
                 conditional: ("te", "て"),
                 volitional: ("tou", "とう")),
        GodanRow(reading: "su", kana: "す", continuative: ("shi", "し"),
                 negative: ("sa", "さ"), te: ("shite", "して"), past: ("shita", "した"),
                 conditional: ("se", "せ"),
                 volitional: ("sou", "そう")),
        GodanRow(reading: "ku", kana: "く", continuative: ("ki", "き"),
                 negative: ("ka", "か"), te: ("ite", "いて"), past: ("ita", "いた"),
                 conditional: ("ke", "け"),
                 volitional: ("kou", "こう")),
        GodanRow(reading: "gu", kana: "ぐ", continuative: ("gi", "ぎ"),
                 negative: ("ga", "が"), te: ("ide", "いで"), past: ("ida", "いだ"),
                 conditional: ("ge", "げ"),
                 volitional: ("gou", "ごう")),
        GodanRow(reading: "nu", kana: "ぬ", continuative: ("ni", "に"),
                 negative: ("na", "な"), te: ("nde", "んで"), past: ("nda", "んだ"),
                 conditional: ("ne", "ね"),
                 volitional: ("nou", "のう")),
        GodanRow(reading: "bu", kana: "ぶ", continuative: ("bi", "び"),
                 negative: ("ba", "ば"), te: ("nde", "んで"), past: ("nda", "んだ"),
                 conditional: ("be", "べ"),
                 volitional: ("bou", "ぼう")),
        GodanRow(reading: "mu", kana: "む", continuative: ("mi", "み"),
                 negative: ("ma", "ま"), te: ("nde", "んで"), past: ("nda", "んだ"),
                 conditional: ("me", "め"),
                 volitional: ("mou", "もう")),
        GodanRow(reading: "ru", kana: "る", continuative: ("ri", "り"),
                 negative: ("ra", "ら"), te: ("tte", "って"), past: ("tta", "った"),
                 conditional: ("re", "れ"),
                 volitional: ("rou", "ろう")),
        GodanRow(reading: "u", kana: "う", continuative: ("i", "い"),
                 negative: ("wa", "わ"), te: ("tte", "って"), past: ("tta", "った"),
                 conditional: ("e", "え"),
                 volitional: ("ou", "おう"))
    ]

    static let iku = GodanRow(
        reading: "ku", kana: "く", continuative: ("ki", "き"),
        negative: ("ka", "か"), te: ("tte", "って"), past: ("tta", "った"),
        conditional: ("ke", "け"),
        volitional: ("kou", "こう")
    )
}
