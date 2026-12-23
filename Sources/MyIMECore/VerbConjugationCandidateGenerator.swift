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
    private struct FollowingExpression: Sendable {
        let requiredVerbForm: VerbConjugationForm
        let readingSuffix: String
        let surfaceSuffix: String
        /// Bare 連用形 and 終止形 of a dictionary verb are dictionary words
        /// themselves, so only verbs derived here are generated bare
        let derivedOnly: Bool
        /// Readings such as `-sou` and `-you` are also common nouns, so
        /// these forms are offered for common verbs only
        let maximumCost: Int?
        /// The verb classes the expression joins; nil joins every class
        let classes: Set<VerbConjugationClass>?

        init(
            _ readingSuffix: String,
            _ surfaceSuffix: String,
            requiring requiredVerbForm: VerbConjugationForm,
            derivedOnly: Bool = false,
            maximumCost: Int? = nil,
            classes: Set<VerbConjugationClass>? = nil
        ) {
            self.requiredVerbForm = requiredVerbForm
            self.readingSuffix = readingSuffix
            self.surfaceSuffix = surfaceSuffix
            self.derivedOnly = derivedOnly
            self.maximumCost = maximumCost
            self.classes = classes
        }

        func allows(_ entry: VerbConjugationDictionary.Entry) -> Bool {
            (maximumCost.map { entry.cost < $0 } ?? true)
                && (classes?.contains(entry.conjugationClass) ?? true)
        }

        var isBareContinuative: Bool {
            readingSuffix.isEmpty && requiredVerbForm == .continuative
        }
    }

    private enum AuxiliaryVerbID: Sendable {
        case iru
        case shimau
        case oku
        case miru
    }

    /// A hiragana auxiliary joined after the テ形 of the preceding verb
    private struct AuxiliaryVerbRule: Sendable {
        let id: AuxiliaryVerbID
        let reading: String
        let surface: String
        let conjugationClass: VerbConjugationClass
        let requiredPrecedingForm: VerbConjugationForm
    }

    private struct AuxiliaryCompound: Sendable {
        let entry: VerbConjugationDictionary.Entry
        let finalAuxiliary: AuxiliaryVerbID
        let base: InflectionBaseIdentity
    }

    private struct ResolvedVerbForm: Sendable {
        let reading: String
        let surface: String
        let cost: Int
        let base: InflectionBaseIdentity
    }

    private struct CompoundVerb: Sendable {
        let entry: VerbConjugationDictionary.Entry
        let base: InflectionBaseIdentity
    }

    private struct VerbFormCacheKey: Hashable, Sendable {
        let reading: String
        let form: VerbConjugationForm
    }

    private static let auxiliaryVerbRules: [AuxiliaryVerbRule] = [
        AuxiliaryVerbRule(
            id: .iru, reading: "iru", surface: "いる",
            conjugationClass: .ichidan, requiredPrecedingForm: .te
        ),
        AuxiliaryVerbRule(
            id: .shimau, reading: "shimau", surface: "しまう",
            conjugationClass: .godan, requiredPrecedingForm: .te
        ),
        AuxiliaryVerbRule(
            id: .oku, reading: "oku", surface: "おく",
            conjugationClass: .godan, requiredPrecedingForm: .te
        ),
        AuxiliaryVerbRule(
            id: .miru, reading: "miru", surface: "みる",
            conjugationClass: .ichidan, requiredPrecedingForm: .te
        )
    ]

    /// 希望を表す「たい」と、その形容詞型の活用
    private static let desireInflections: [FollowingExpression] = [
        FollowingExpression("takunakatta", "たくなかった", requiring: .continuative),
        FollowingExpression("takereba", "たければ", requiring: .continuative),
        FollowingExpression("takunai", "たくない", requiring: .continuative),
        FollowingExpression("takatta", "たかった", requiring: .continuative),
        FollowingExpression("takute", "たくて", requiring: .continuative),
        FollowingExpression("tai", "たい", requiring: .continuative)
    ]

    /// 「たい」の活用ではなく「たく + なる」で構成される表現
    private static let desireChanges: [FollowingExpression] = [
        FollowingExpression("takunaranai", "たくならない", requiring: .continuative),
        FollowingExpression("takunatta", "たくなった", requiring: .continuative),
        FollowingExpression("takunaru", "たくなる", requiring: .continuative)
    ]

    private static let otherFollowings: [FollowingExpression] = [
        FollowingExpression("", "", requiring: .continuative, derivedOnly: true),
        // 記録し and 記録する of a noun taking する are no dictionary words
        // of their own
        FollowingExpression("", "", requiring: .continuative, classes: [.suru]),
        FollowingExpression("", "", requiring: .terminal, classes: [.suru]),
        // 命令形 of する: しろ after the 未然形 し and せよ after せ; other
        // classes form their imperative differently
        FollowingExpression("ro", "ろ", requiring: .negative, classes: [.suru]),
        FollowingExpression("yo", "よ", requiring: .beforeZu, classes: [.suru]),
        FollowingExpression("", "", requiring: .terminal, derivedOnly: true),
        FollowingExpression("", "", requiring: .te),
        FollowingExpression("", "", requiring: .past),
        FollowingExpression("masendeshita", "ませんでした", requiring: .continuative),
        FollowingExpression("masu", "ます", requiring: .continuative),
        FollowingExpression("mashita", "ました", requiring: .continuative),
        FollowingExpression("masen", "ません", requiring: .continuative),
        FollowingExpression("nagara", "ながら", requiring: .continuative),
        FollowingExpression("mashou", "ましょう", requiring: .continuative),
        FollowingExpression("masuka", "ますか", requiring: .continuative),
        FollowingExpression(
            "",
            "",
            requiring: .volitional,
            maximumCost: commonVerbCost
        ),
        FollowingExpression(
            "ka",
            "か",
            requiring: .volitional,
            maximumCost: commonVerbCost
        ),
        FollowingExpression(
            "nakerebanaranai",
            "なければならない",
            requiring: .negative
        ),
        FollowingExpression("nakutemoii", "なくてもいい", requiring: .negative),
        FollowingExpression(
            "nakunarimashita",
            "なくなりました",
            requiring: .negative
        ),
        FollowingExpression(
            "nakunarimasu",
            "なくなります",
            requiring: .negative
        ),
        FollowingExpression("nakunatta", "なくなった", requiring: .negative),
        FollowingExpression("nakunatte", "なくなって", requiring: .negative),
        FollowingExpression("nakunaru", "なくなる", requiring: .negative),
        FollowingExpression("beki", "べき", requiring: .beforeBeki),
        FollowingExpression("kamoshirenai", "かもしれない", requiring: .terminal),
        FollowingExpression("kotogaaru", "ことがある", requiring: .past),
        FollowingExpression("nai", "ない", requiring: .negative),
        FollowingExpression("nakatta", "なかった", requiring: .negative),
        FollowingExpression("nakereba", "なければ", requiring: .negative),
        FollowingExpression("nakute", "なくて", requiring: .negative),
        FollowingExpression("naide", "ないで", requiring: .negative),
        FollowingExpression("zu", "ず", requiring: .beforeZu),
        FollowingExpression("zuni", "ずに", requiring: .beforeZu),
        FollowingExpression("ba", "ば", requiring: .conditional),
        FollowingExpression("ra", "ら", requiring: .past),
        FollowingExpression("ri", "り", requiring: .past),
        FollowingExpression("na", "な", requiring: .terminal),
        FollowingExpression("node", "ので", requiring: .terminal),
        FollowingExpression("kara", "から", requiring: .terminal),
        FollowingExpression("kedo", "けど", requiring: .terminal),
        FollowingExpression("keredo", "けれど", requiring: .terminal)
    ]

    /// Expressions joined directly to the テ形 rather than conjugated
    /// auxiliary verbs
    private static let teFollowings: [FollowingExpression] = [
        ("mo", "も"), ("kara", "から"),
        ("moii", "もいい"), ("hanaranai", "はならない"), ("aru", "ある")
    ].map { FollowingExpression($0.0, $0.1, requiring: .te) }

    private static let maximumBareContinuativeCandidates = 1

    /// Mozc costs of everyday verbs such as 行く and 書く stay below this,
    /// while 脱す and 議す, whose 意向形 read like 脱走 and 偽装, do not
    private static let commonVerbCost = 4500

    /// Verbs of one reading within this cost of the most common one join
    /// compounds such as 書き込む and 描き込む
    private static let compoundHeadCostRange = 1000

    private static let followingExpressions =
        desireChanges + desireInflections + otherFollowings + teFollowings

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
        let reading = RomajiCanonicalizer.canonicalInput(from: input)
        var costs: [
            String: (cost: Int, order: Int, bases: Set<InflectionBaseIdentity>)
        ] = [:]
        var bareContinuatives: [
            (surface: String, cost: Int, base: InflectionBaseIdentity)
        ] = []
        var primaryVerbFormCache: [VerbFormCacheKey: [ResolvedVerbForm]] = [:]
        func record(
            _ candidate: String,
            cost: Int,
            base: InflectionBaseIdentity
        ) {
            let order = costs[candidate]?.order ?? costs.count
            var bases = costs[candidate]?.bases ?? []
            bases.insert(base)
            costs[candidate] = (
                min(cost, costs[candidate]?.cost ?? .max),
                order,
                bases
            )
        }
        for following in Self.followingExpressions
        where !following.derivedOnly
            && reading.hasSuffix(following.readingSuffix) {
            let formReading = String(
                reading.dropLast(following.readingSuffix.count)
            )
            guard !formReading.isEmpty else { continue }
            for baseReading in Self.baseReadings(
                forming: formReading,
                as: following.requiredVerbForm
            ) {
                let kanaReading = RomajiConverter().hiragana(from: baseReading)
                for entry in dictionary.entries(for: baseReading)
                where entry.surface != kanaReading && following.allows(entry) {
                    guard let conjugated = Self.conjugate(
                        entry,
                        to: following.requiredVerbForm
                    ), conjugated.reading == formReading else { continue }
                    record(
                        conjugated.surface + following.surfaceSuffix,
                        cost: entry.cost,
                        base: Self.baseIdentity(for: entry)
                    )
                }
            }
        }
        // A passive or causative verb is an ichidan verb, so it takes the
        // same expressions after the same ichidan forms
        for following in Self.followingExpressions
        where reading.hasSuffix(following.readingSuffix) {
            let formReading = String(
                reading.dropLast(following.readingSuffix.count)
            )
            let formEnding = Self.nonGodanEnding(
                .ichidan,
                following.requiredVerbForm
            ).reading
            guard formReading.hasSuffix(formEnding) else { continue }
            let derivedReading = String(
                formReading.dropLast(formEnding.count)
            ) + "ru"
            for rule in Self.voiceReverseRules
            where derivedReading.hasSuffix(rule.derivedEnding) {
                let baseReading = String(
                    derivedReading.dropLast(rule.derivedEnding.count)
                ) + rule.baseEnding
                for entry in dictionary.entries(for: baseReading)
                where entry.conjugationClass == rule.conjugationClass
                    && following.allows(entry)
                    && Self.allowsDerivation(entry, rule: rule) {
                    guard let derived = Self.derive(entry, as: rule.voice),
                          let conjugated = Self.conjugate(
                            derived,
                            to: following.requiredVerbForm
                          ),
                          conjugated.reading == formReading else { continue }
                    // A potential form such as 買える reads like the ichidan
                    // verb 変える, whose own forms stay ahead of it
                    let cost = rule.voice == .potential
                        ? entry.cost + Self.commonVerbCost
                        : entry.cost
                    if following.isBareContinuative {
                        bareContinuatives.append((
                            conjugated.surface,
                            cost,
                            Self.baseIdentity(for: entry)
                        ))
                    } else {
                        record(
                            conjugated.surface + following.surfaceSuffix,
                            cost: cost,
                            base: Self.baseIdentity(for: entry)
                        )
                    }
                }
            }
        }
        // Auxiliary verbs joined after a テ形 conjugate as ordinary
        // verbs. Only しまう -> いる may form a second auxiliary level
        for following in Self.followingExpressions
        where reading.hasSuffix(following.readingSuffix) {
            let formReading = String(
                reading.dropLast(following.readingSuffix.count)
            )
            guard !formReading.isEmpty else { continue }
            for auxiliary in auxiliaryVerbs(
                forming: formReading,
                as: following.requiredVerbForm,
                maximumDepth: 2,
                primaryFormCache: &primaryVerbFormCache
            ) where following.allows(auxiliary.entry) {
                guard let conjugated = Self.conjugate(
                    auxiliary.entry,
                    to: following.requiredVerbForm
                ), conjugated.reading == formReading else { continue }
                if following.isBareContinuative {
                    bareContinuatives.append(
                        (
                            conjugated.surface,
                            auxiliary.entry.cost,
                            auxiliary.base
                        )
                    )
                } else {
                    record(
                        conjugated.surface + following.surfaceSuffix,
                        cost: auxiliary.entry.cost,
                        base: auxiliary.base
                    )
                }
            }
        }
        // Compounds such as し終わる conjugate as the verb joined last
        for following in Self.followingExpressions
        where reading.hasSuffix(following.readingSuffix) {
            let formReading = String(
                reading.dropLast(following.readingSuffix.count)
            )
            guard !formReading.isEmpty else { continue }
            for compound in compoundVerbs(
                forming: formReading,
                as: following.requiredVerbForm
            ) where following.allows(compound.entry) {
                guard let conjugated = Self.conjugate(
                    compound.entry,
                    to: following.requiredVerbForm
                ), conjugated.reading == formReading else { continue }
                if following.isBareContinuative {
                    bareContinuatives.append(
                        (
                            conjugated.surface,
                            compound.entry.cost,
                            compound.base
                        )
                    )
                } else {
                    record(
                        conjugated.surface + following.surfaceSuffix,
                        cost: compound.entry.cost,
                        base: compound.base
                    )
                }
            }
        }
        // A bare stem such as つかれ fits many verbs, so only the most
        // common ones are offered
        for (surface, cost, base) in bareContinuatives
            .sorted(by: { $0.cost < $1.cost })
            .prefix(Self.maximumBareContinuativeCandidates) {
            record(surface, cost: cost, base: base)
        }
        return costs.sorted {
            ($0.value.cost, $0.value.order) < ($1.value.cost, $1.value.order)
        }.map { item in
            GeneratedInflectionCandidate(
                text: item.key,
                bases: item.value.bases.sorted {
                    $0.historyKey < $1.historyKey
                }
            )
        }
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
    /// left out, as the automatic kana covers the latter
    private static func allowsDerivation(
        _ entry: VerbConjugationDictionary.Entry,
        rule: VoiceReverseRule
    ) -> Bool {
        guard rule.voice == .potential else { return true }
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
                    as: .continuative
                ) {
                    for head in dictionary.entries(for: headReading)
                    where Self.allowsCompound(head, rule: rule) {
                        guard let continuative = Self.conjugate(
                            head,
                            to: .continuative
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
                        base: Self.baseIdentity(for: head.entry)
                    ))
                }
            }
        }
        return compounds
    }

    /// Auxiliary compounds whose last verb produces `formReading`
    ///
    /// Each recursive level removes one auxiliary reading before resolving
    /// the preceding テ形, so the search always becomes shorter
    private func auxiliaryVerbs(
        forming formReading: String,
        as form: VerbConjugationForm,
        maximumDepth: Int,
        primaryFormCache: inout [VerbFormCacheKey: [ResolvedVerbForm]]
    ) -> [AuxiliaryCompound] {
        guard maximumDepth > 0 else { return [] }
        var compounds: [AuxiliaryCompound] = []
        for compoundReading in Self.baseReadings(
            forming: formReading,
            as: form
        ) {
            for rule in Self.auxiliaryVerbRules
            where compoundReading.hasSuffix(rule.reading) {
                let precedingTeReading = String(
                    compoundReading.dropLast(rule.reading.count)
                )
                guard !precedingTeReading.isEmpty else { continue }

                var precedingForms = primaryVerbForms(
                    forming: precedingTeReading,
                    as: rule.requiredPrecedingForm,
                    cache: &primaryFormCache
                )
                if maximumDepth > 1 {
                    for preceding in auxiliaryVerbs(
                        forming: precedingTeReading,
                        as: rule.requiredPrecedingForm,
                        maximumDepth: maximumDepth - 1,
                        primaryFormCache: &primaryFormCache
                    ) where Self.allowsAuxiliaryPair(
                        preceding.finalAuxiliary,
                        followedBy: rule.id
                    ) {
                        guard let conjugated = Self.conjugate(
                            preceding.entry,
                            to: rule.requiredPrecedingForm
                        ), conjugated.reading == precedingTeReading else {
                            continue
                        }
                        precedingForms.append(ResolvedVerbForm(
                            reading: conjugated.reading,
                            surface: conjugated.surface,
                            cost: preceding.entry.cost,
                            base: preceding.base
                        ))
                    }
                }

                for preceding in precedingForms {
                    compounds.append(AuxiliaryCompound(
                        entry: VerbConjugationDictionary.Entry(
                            reading: preceding.reading + rule.reading,
                            surface: preceding.surface + rule.surface,
                            conjugationClass: rule.conjugationClass,
                            cost: preceding.cost
                        ),
                        finalAuxiliary: rule.id,
                        base: preceding.base
                    ))
                }
            }
        }
        return compounds
    }

    /// Direct, derived, and continuative-compound verbs that produce one
    /// requested form, excluding auxiliary compounds
    private func primaryVerbForms(
        forming formReading: String,
        as form: VerbConjugationForm,
        cache: inout [VerbFormCacheKey: [ResolvedVerbForm]]
    ) -> [ResolvedVerbForm] {
        let cacheKey = VerbFormCacheKey(reading: formReading, form: form)
        if let cached = cache[cacheKey] { return cached }
        var forms: [ResolvedVerbForm] = []
        for baseReading in Self.baseReadings(forming: formReading, as: form) {
            let kanaReading = RomajiConverter().hiragana(from: baseReading)
            for entry in dictionary.entries(for: baseReading)
            where entry.surface != kanaReading {
                guard let conjugated = Self.conjugate(entry, to: form),
                      conjugated.reading == formReading else { continue }
                forms.append(ResolvedVerbForm(
                    reading: conjugated.reading,
                    surface: conjugated.surface,
                    cost: entry.cost,
                    base: Self.baseIdentity(for: entry)
                ))
            }
        }

        let formEnding = Self.nonGodanEnding(.ichidan, form).reading
        if formReading.hasSuffix(formEnding) {
            let derivedReading = String(
                formReading.dropLast(formEnding.count)
            ) + "ru"
            for rule in Self.voiceReverseRules
            where derivedReading.hasSuffix(rule.derivedEnding) {
                let baseReading = String(
                    derivedReading.dropLast(rule.derivedEnding.count)
                ) + rule.baseEnding
                for entry in dictionary.entries(for: baseReading)
                where entry.conjugationClass == rule.conjugationClass
                    && Self.allowsDerivation(entry, rule: rule) {
                    guard let derived = Self.derive(entry, as: rule.voice),
                          let conjugated = Self.conjugate(derived, to: form),
                          conjugated.reading == formReading else { continue }
                    forms.append(ResolvedVerbForm(
                        reading: conjugated.reading,
                        surface: conjugated.surface,
                        cost: rule.voice == .potential
                            ? entry.cost + Self.commonVerbCost
                            : entry.cost,
                        base: Self.baseIdentity(for: entry)
                    ))
                }
            }
        }

        for compound in compoundVerbs(forming: formReading, as: form) {
            guard let conjugated = Self.conjugate(compound.entry, to: form),
                  conjugated.reading == formReading else { continue }
            forms.append(ResolvedVerbForm(
                reading: conjugated.reading,
                surface: conjugated.surface,
                cost: compound.entry.cost,
                base: compound.base
            ))
        }
        cache[cacheKey] = forms
        return forms
    }

    private static func allowsAuxiliaryPair(
        _ first: AuxiliaryVerbID,
        followedBy second: AuxiliaryVerbID
    ) -> Bool {
        first == .shimau && second == .iru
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
                with: ("sa", "さ")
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
                .beforeZu: ("", "")
            ]
        case .suru:
            endings = [
                .continuative: ("shi", "し"), .negative: ("shi", "し"),
                .te: ("shite", "して"), .past: ("shita", "した"),
                .conditional: ("sure", "すれ"), .terminal: ("suru", "する"),
                .volitional: ("shiyou", "しよう"), .beforeBeki: ("su", "す"),
                .beforeZu: ("se", "せ")
            ]
        case .zuru:
            endings = [
                .continuative: ("ji", "じ"), .negative: ("ji", "じ"),
                .te: ("jite", "じて"), .past: ("jita", "じた"),
                .conditional: ("zure", "ずれ"), .terminal: ("zuru", "ずる"),
                .volitional: ("jiyou", "じよう"), .beforeBeki: ("zuru", "ずる"),
                .beforeZu: ("ze", "ぜ")
            ]
        case .kuru:
            endings = [
                .continuative: ("ki", "き"), .negative: ("ko", "こ"),
                .te: ("kite", "きて"), .past: ("kita", "きた"),
                .conditional: ("kure", "くれ"), .terminal: ("kuru", "くる"),
                .volitional: ("koyou", "こよう"), .beforeBeki: ("kuru", "くる"),
                .beforeZu: ("ko", "こ")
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

        var suruSuffix: (reading: String, surface: String)? {
            switch self {
            case .potential: nil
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
        case .continuative: continuative
        case .negative, .beforeZu: negative
        case .te: te
        case .past: past
        case .conditional: conditional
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
