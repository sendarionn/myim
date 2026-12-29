/// Forms of an i-adjective, and of words such as たい and ない that
/// conjugate as one
enum AdjectiveForm: Sendable, CaseIterable, Hashable {
    /// 連用形 such as 高く
    case adverbial
    /// テ形 such as 高くて
    case te
    /// 過去形 such as 高かった
    case past
    /// 仮定形 such as 高けれ in 高ければ
    case conditional
    /// 終止形 such as 高い
    case terminal

    /// What replaces the い of the basic form
    var ending: (reading: String, kana: String) {
        switch self {
        case .adverbial: ("ku", "く")
        case .te: ("kute", "くて")
        case .past: ("katta", "かった")
        case .conditional: ("kere", "けれ")
        case .terminal: ("i", "い")
        }
    }
}

/// The form a word must take before a connection
enum ConnectableForm: Hashable, Sendable {
    case verb(VerbConjugationForm)
    case adjective(AdjectiveForm)

    static let all = VerbConjugationForm.allCases.map(Self.verb)
        + AdjectiveForm.allCases.map(Self.adjective)
}

/// How a word conjugates once it is joined
enum ConnectedWordClass: Hashable, Sendable {
    case verb(VerbConjugationClass)
    case iAdjective
}

/// One step of a generated word: the dictionary word it starts from, or a
/// rule applied to it
enum ConnectionStep: Hashable, Sendable {
    /// A dictionary verb, its 受身 and 使役, or a compound such as 書き直す
    case verb
    /// A potential form such as 読める
    case potentialVerb
    /// A dictionary i-adjective
    case adjective
    case iru
    case shimau
    case oku
    case miru
    /// たい
    case desire
    /// ない
    case negation
    /// やすい and にくい
    case ease
    /// ほしい
    case request
    /// なる
    case become
}

/// A word joined after one form of the word before it, conjugating as its
/// own class from then on, as やすい after the 連用形 in 読みやすい
struct ConnectionRule: Sendable {
    let step: ConnectionStep
    let requiredForm: ConnectableForm
    let wordClass: ConnectedWordClass
    /// The steps the rule may directly follow; a pair missing here is
    /// never generated
    let follows: Set<ConnectionStep>
    /// The joined word in each of its forms
    let forms: [ConnectableForm: (reading: String, surface: String)]

    init(
        _ step: ConnectionStep,
        _ reading: String,
        _ surface: String,
        _ wordClass: ConnectedWordClass,
        requiring requiredForm: ConnectableForm,
        after follows: Set<ConnectionStep>
    ) {
        self.step = step
        self.requiredForm = requiredForm
        self.wordClass = wordClass
        self.follows = follows
        var forms: [ConnectableForm: (reading: String, surface: String)] = [:]
        for form in ConnectableForm.all {
            switch (wordClass, form) {
            case let (.verb(conjugationClass), .verb(verbForm)):
                forms[form] = VerbConjugationCandidateGenerator.conjugate(
                    VerbConjugationDictionary.Entry(
                        reading: reading,
                        surface: surface,
                        conjugationClass: conjugationClass,
                        cost: 0
                    ),
                    to: verbForm
                )
            case let (.iAdjective, .adjective(adjectiveForm)):
                let ending = adjectiveForm.ending
                forms[form] = (
                    reading.dropLast() + ending.reading,
                    surface.dropLast() + ending.kana
                )
            default:
                continue
            }
        }
        self.forms = forms
    }

    /// The most rules one candidate may take, enough for
    /// 残ってしまっていたくならない
    static let maximumSteps = 5

    static let all: [ConnectionRule] = [
        // Auxiliary verbs after a テ形; しまう -> いる is the only pair of
        // them
        ConnectionRule(
            .iru, "iru", "いる", .verb(.ichidan), requiring: .verb(.te),
            after: [.verb, .potentialVerb, .shimau, .become]
        ),
        ConnectionRule(
            .shimau, "shimau", "しまう", .verb(.godan), requiring: .verb(.te),
            after: [.verb, .potentialVerb, .become]
        ),
        ConnectionRule(
            .oku, "oku", "おく", .verb(.godan), requiring: .verb(.te),
            after: [.verb, .potentialVerb]
        ),
        ConnectionRule(
            .miru, "miru", "みる", .verb(.ichidan), requiring: .verb(.te),
            after: [.verb, .potentialVerb]
        ),
        ConnectionRule(
            .request, "hoshii", "ほしい", .iAdjective, requiring: .verb(.te),
            after: [.verb, .iru, .shimau, .oku, .miru, .become]
        ),
        ConnectionRule(
            .ease, "yasui", "やすい", .iAdjective,
            requiring: .verb(.continuative), after: [.verb, .become]
        ),
        ConnectionRule(
            .ease, "nikui", "にくい", .iAdjective,
            requiring: .verb(.continuative), after: [.verb, .become]
        ),
        ConnectionRule(
            .desire, "tai", "たい", .iAdjective,
            requiring: .verb(.continuative),
            after: [
                .verb, .potentialVerb, .iru, .shimau, .oku, .miru, .become
            ]
        ),
        ConnectionRule(
            .negation, "nai", "ない", .iAdjective, requiring: .verb(.negative),
            after: [
                .verb, .potentialVerb, .iru, .shimau, .oku, .miru, .become
            ]
        ),
        ConnectionRule(
            .negation, "nai", "ない", .iAdjective,
            requiring: .adjective(.adverbial),
            after: [.adjective, .desire, .ease, .request]
        ),
        ConnectionRule(
            .become, "naru", "なる", .verb(.godan),
            requiring: .adjective(.adverbial),
            after: [.adjective, .desire, .negation, .ease, .request]
        )
    ]
}

/// A hiragana expression that closes a candidate after one form of its
/// last word; an empty one leaves the form as it is
struct FollowingExpression: Sendable {
    let requiredForm: ConnectableForm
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
    /// The steps the expression may follow; nil follows every step
    let steps: Set<ConnectionStep>?

    private init(
        _ readingSuffix: String,
        _ surfaceSuffix: String,
        form requiredForm: ConnectableForm,
        derivedOnly: Bool = false,
        maximumCost: Int? = nil,
        classes: Set<VerbConjugationClass>? = nil,
        steps: Set<ConnectionStep>? = nil
    ) {
        self.requiredForm = requiredForm
        self.readingSuffix = readingSuffix
        self.surfaceSuffix = surfaceSuffix
        self.derivedOnly = derivedOnly
        self.maximumCost = maximumCost
        self.classes = classes
        self.steps = steps
    }

    private init(
        _ readingSuffix: String,
        _ surfaceSuffix: String,
        requiring form: VerbConjugationForm,
        derivedOnly: Bool = false,
        maximumCost: Int? = nil,
        classes: Set<VerbConjugationClass>? = nil
    ) {
        self.init(
            readingSuffix, surfaceSuffix, form: .verb(form),
            derivedOnly: derivedOnly, maximumCost: maximumCost,
            classes: classes
        )
    }

    private init(
        _ readingSuffix: String,
        _ surfaceSuffix: String,
        requiring form: AdjectiveForm,
        after steps: Set<ConnectionStep>? = nil
    ) {
        self.init(
            readingSuffix, surfaceSuffix, form: .adjective(form), steps: steps
        )
    }

    func allows(_ word: ConnectedForm) -> Bool {
        (maximumCost.map { word.classCost < $0 } ?? true)
            && (classes.map { allowed in
                guard case let .verb(value) = word.wordClass else { return false }
                return allowed.contains(value)
            } ?? true)
            && (steps.map { allowed in
                word.steps.last.map(allowed.contains) ?? false
            } ?? true)
            && !(derivedOnly && word.isDictionaryVerb)
    }

    var isBareContinuative: Bool {
        readingSuffix.isEmpty && requiredForm == .verb(.continuative)
    }

    static let all = verbExpressions + adjectiveExpressions

    private static let commonVerbCost =
        VerbConjugationCandidateGenerator.commonVerbCost

    private static let verbExpressions: [FollowingExpression] = [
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
            "", "", requiring: .volitional, maximumCost: commonVerbCost
        ),
        FollowingExpression(
            "ka", "か", requiring: .volitional, maximumCost: commonVerbCost
        ),
        FollowingExpression("beki", "べき", requiring: .beforeBeki),
        FollowingExpression("kamoshirenai", "かもしれない", requiring: .terminal),
        FollowingExpression("kotogaaru", "ことがある", requiring: .past),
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
        FollowingExpression("keredo", "けれど", requiring: .terminal),
        FollowingExpression("mo", "も", requiring: .te),
        FollowingExpression("kara", "から", requiring: .te),
        FollowingExpression("moii", "もいい", requiring: .te),
        FollowingExpression("hanaranai", "はならない", requiring: .te),
        FollowingExpression("aru", "ある", requiring: .te)
    ]

    /// Words that sentence endings follow here; after たい and ない they
    /// would read like nouns, as 期待から and 国内から do
    private static let closedAdjectives: Set<ConnectionStep> = [.ease, .request]

    private static let adjectiveExpressions: [FollowingExpression] = [
        // The basic form of an adjective is a dictionary word
        FollowingExpression(
            "", "", requiring: .terminal,
            after: [.desire, .negation, .ease, .request]
        ),
        // A bare 買いたく reads like the noun 開拓, so たく and なく are left
        // out
        FollowingExpression(
            "", "", requiring: .adverbial, after: [.adjective, .ease, .request]
        ),
        FollowingExpression("", "", requiring: .te),
        FollowingExpression("", "", requiring: .past),
        FollowingExpression("ba", "ば", requiring: .conditional),
        FollowingExpression("mo", "も", requiring: .te),
        FollowingExpression("ra", "ら", requiring: .past),
        FollowingExpression("moii", "もいい", requiring: .te, after: [.negation]),
        FollowingExpression(
            "banaranai", "ばならない", requiring: .conditional, after: [.negation]
        ),
        FollowingExpression(
            "desu", "です", requiring: .terminal, after: closedAdjectives
        ),
        FollowingExpression(
            "kamoshirenai", "かもしれない", requiring: .terminal,
            after: closedAdjectives
        ),
        FollowingExpression("na", "な", requiring: .terminal, after: closedAdjectives),
        FollowingExpression("node", "ので", requiring: .terminal, after: closedAdjectives),
        FollowingExpression("kara", "から", requiring: .terminal, after: closedAdjectives),
        FollowingExpression("kedo", "けど", requiring: .terminal, after: closedAdjectives),
        FollowingExpression("keredo", "けれど", requiring: .terminal, after: closedAdjectives)
    ]
}

/// A word in the form a rule or expression asked for, with the dictionary
/// word and the rules that made it
struct ConnectedForm: Sendable {
    let surface: String
    let wordClass: ConnectedWordClass
    /// Orders the candidates; lower comes first
    let cost: Int
    /// The cost a condition on common verbs looks at
    let classCost: Int
    let base: InflectionBaseIdentity
    let steps: [ConnectionStep]
    /// A verb taken from the dictionary as it is
    let isDictionaryVerb: Bool
    /// Orders candidates of the same cost by how they are made
    let stage: Int
}

/// Finds the words that take one form for a reading, by reading the rules
/// off its end and looking up what remains
///
/// Every rule removes its own reading, and only registered pairs of rules
/// are joined up to `ConnectionRule.maximumSteps`, so the search ends.
/// Results are kept for one conversion by reading, form, and rules left
struct ConnectionSearch {
    private struct RootKey: Hashable {
        let reading: String
        let form: ConnectableForm
    }

    private struct Key: Hashable {
        let root: RootKey
        let remainingSteps: Int
    }

    /// The dictionary words whose given form has the given reading
    private let roots: (String, ConnectableForm) -> [ConnectedForm]
    private var rootCache: [RootKey: [ConnectedForm]] = [:]
    private var cache: [Key: [ConnectedForm]] = [:]

    init(roots: @escaping (String, ConnectableForm) -> [ConnectedForm]) {
        self.roots = roots
    }

    /// Every candidate of the whole input, one for each expression and
    /// word that gives it
    mutating func matches(
        for reading: String
    ) -> [(expression: FollowingExpression, word: ConnectedForm)] {
        var result: [(FollowingExpression, ConnectedForm)] = []
        for expression in FollowingExpression.all
        where reading.hasSuffix(expression.readingSuffix) {
            let formReading = String(
                reading.dropLast(expression.readingSuffix.count)
            )
            for word in words(
                forming: formReading,
                as: expression.requiredForm,
                remainingSteps: ConnectionRule.maximumSteps
            ) where expression.allows(word) {
                result.append((expression, word))
            }
        }
        return result
    }

    private mutating func words(
        forming reading: String,
        as form: ConnectableForm,
        remainingSteps: Int
    ) -> [ConnectedForm] {
        guard !reading.isEmpty else { return [] }
        let rootKey = RootKey(reading: reading, form: form)
        let key = Key(root: rootKey, remainingSteps: remainingSteps)
        if let cached = cache[key] { return cached }
        var result: [ConnectedForm]
        if let cached = rootCache[rootKey] {
            result = cached
        } else {
            result = roots(reading, form)
            rootCache[rootKey] = result
        }
        if remainingSteps > 0 {
            for rule in ConnectionRule.all {
                guard let joined = rule.forms[form],
                      reading.hasSuffix(joined.reading) else { continue }
                for preceding in words(
                    forming: String(reading.dropLast(joined.reading.count)),
                    as: rule.requiredForm,
                    remainingSteps: remainingSteps - 1
                ) {
                    guard let last = preceding.steps.last,
                          rule.follows.contains(last),
                          !preceding.steps.contains(rule.step) else { continue }
                    result.append(ConnectedForm(
                        surface: preceding.surface + joined.surface,
                        wordClass: rule.wordClass,
                        cost: preceding.cost,
                        classCost: preceding.cost,
                        base: preceding.base,
                        steps: preceding.steps + [rule.step],
                        isDictionaryVerb: false,
                        stage: rule.requiredForm == .verb(.te)
                            ? VerbConjugationCandidateGenerator.auxiliaryStage
                            : preceding.stage
                    ))
                }
            }
        }
        cache[key] = result
        return result
    }
}
