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
    /// 語幹 before さ and み, such as 高
    case stem
    /// 語幹 before the そう of appearance, such as 高, 良さ, and なさ
    case appearanceStem
    /// 語幹 before 過ぎる, such as 高, 良, and なさ
    case excessStem

    var isStem: Bool {
        switch self {
        case .stem, .appearanceStem, .excessStem: true
        case .adverbial, .te, .past, .conditional, .terminal: false
        }
    }

    /// What replaces the い of the basic form
    func ending(
        for variety: AdjectiveVariety = .regular
    ) -> (reading: String, kana: String) {
        switch self {
        case .adverbial: ("ku", "く")
        case .te: ("kute", "くて")
        case .past: ("katta", "かった")
        case .conditional: ("kere", "けれ")
        case .terminal: ("i", "い")
        case .stem: ("", "")
        case .appearanceStem: variety == .regular ? ("", "") : ("sa", "さ")
        case .excessStem: variety == .nai ? ("sa", "さ") : ("", "")
        }
    }
}

/// The adjectives whose stem takes さ before そう or 過ぎる
enum AdjectiveVariety: Sendable {
    case regular
    /// よい and words made with 良い
    case yoi
    /// ない and words made with it, such as 仕方ない, but not 少ない or
    /// つまらない, whose ない is part of the word
    case nai

    init(reading: String, surface: String) {
        if reading == "yoi" || surface.hasSuffix("良い") {
            self = .yoi
        } else if reading == "nai" || surface.hasSuffix("無い")
            || surface.hasSuffix("違いない") || Self.isNounWithNai(surface) {
            self = .nai
        } else {
            self = .regular
        }
    }

    /// Two or more letters ending in kanji before ない, as in 申し訳ない
    private static func isNounWithNai(_ surface: String) -> Bool {
        guard surface.hasSuffix("ない") else { return false }
        let noun = surface.dropLast(2)
        guard noun.count >= 2, let last = noun.unicodeScalars.last else {
            return false
        }
        return (0x3400...0x9fff).contains(last.value)
    }
}

/// The form a word must take before a connection
enum ConnectableForm: Hashable, Sendable {
    case verb(VerbConjugationForm)
    case adjective(AdjectiveForm)
    /// A noun or na-adjective stem as it is
    case nominal

    static let all = VerbConjugationForm.allCases.map(Self.verb)
        + AdjectiveForm.allCases.map(Self.adjective)
}

/// How a word conjugates once it is joined
enum ConnectedWordClass: Hashable, Sendable {
    case verb(VerbConjugationClass)
    case iAdjective
    case nominal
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
    /// A dictionary noun
    case noun
    /// A dictionary na-adjective stem
    case naAdjective
    case iru
    case shimau
    case oku
    case miru
    /// たい
    case desire
    /// ない
    case negation
    /// やすい, にくい, づらい, and がたい
    case ease
    /// ほしい
    case request
    /// なる, になる, and ようになる
    case become
    /// くする, にする, ようにする, and ことにする
    case make
    /// ていく
    case go
    /// てくる
    case come
    /// てあげる
    case give
    /// てもらう
    case receive
    /// てくれる
    case favor
    /// てある
    case aru
    /// ようとする
    case attempt
    /// ことができる
    case ability
    /// 過ぎる after an adjective
    case excess
}

/// A word joined after one form of the word before it, conjugating as its
/// own class from then on, as やすい after the 連用形 in 読みやすい
struct ConnectionRule: Sendable {
    let step: ConnectionStep
    let reading: String
    let surface: String
    let requiredForm: ConnectableForm
    let wordClass: ConnectedWordClass
    /// The steps the rule may directly follow; a pair missing here is
    /// never generated
    let follows: Set<ConnectionStep>
    /// Candidates made with the rule come after those the other rules,
    /// adjectives, and particles give for the same reading
    let isSupplementary: Bool
    /// The joined word in each of its forms
    let forms: [ConnectableForm: (reading: String, surface: String)]

    init(
        _ step: ConnectionStep,
        _ reading: String,
        _ surface: String,
        _ wordClass: ConnectedWordClass,
        requiring requiredForm: ConnectableForm,
        after follows: Set<ConnectionStep>,
        without missingForms: Set<VerbConjugationForm> = [],
        isSupplementary: Bool = false
    ) {
        self.step = step
        self.reading = reading
        self.surface = surface
        self.isSupplementary = isSupplementary
        self.requiredForm = requiredForm
        self.wordClass = wordClass
        self.follows = follows
        var forms: [ConnectableForm: (reading: String, surface: String)] = [:]
        for form in ConnectableForm.all {
            switch (wordClass, form) {
            case let (.verb(conjugationClass), .verb(verbForm))
                where !missingForms.contains(verbForm):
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
                let ending = adjectiveForm.ending(
                    for: AdjectiveVariety(reading: reading, surface: surface)
                )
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

    static let all = basicRules + supplementaryRules

    private static let basicRules: [ConnectionRule] = [
        ConnectionRule(
            .iru, "iru", "いる", .verb(.ichidan), requiring: .verb(.te),
            after: [
                .verb, .potentialVerb, .shimau, .become, .make, .go, .come,
                .give, .receive, .favor, .attempt, .excess
            ]
        ),
        ConnectionRule(
            .shimau, "shimau", "しまう", .verb(.godan), requiring: .verb(.te),
            after: [
                .verb, .potentialVerb, .become, .make, .come, .receive,
                .excess
            ]
        ),
        ConnectionRule(
            .oku, "oku", "おく", .verb(.godan), requiring: .verb(.te),
            after: [.verb, .potentialVerb, .make, .receive]
        ),
        ConnectionRule(
            .miru, "miru", "みる", .verb(.ichidan), requiring: .verb(.te),
            after: [.verb, .potentialVerb, .make, .receive]
        ),
        ConnectionRule(
            .request, "hoshii", "ほしい", .iAdjective, requiring: .verb(.te),
            after: [
                .verb, .iru, .shimau, .oku, .miru, .become, .make, .go, .come
            ]
        ),
        ConnectionRule(
            .ease, "yasui", "やすい", .iAdjective,
            requiring: .verb(.continuative), after: [.verb, .become, .make]
        ),
        ConnectionRule(
            .ease, "nikui", "にくい", .iAdjective,
            requiring: .verb(.continuative), after: [.verb, .become, .make]
        ),
        ConnectionRule(
            .ease, "zurai", "づらい", .iAdjective,
            requiring: .verb(.continuative), after: [.verb, .become, .make]
        ),
        ConnectionRule(
            .ease, "gatai", "がたい", .iAdjective,
            requiring: .verb(.continuative), after: [.verb]
        ),
        ConnectionRule(
            .desire, "tai", "たい", .iAdjective,
            requiring: .verb(.continuative),
            after: [
                .verb, .potentialVerb, .iru, .shimau, .oku, .miru, .become,
                .make, .go, .come, .give, .receive
            ]
        ),
        ConnectionRule(
            .negation, "nai", "ない", .iAdjective, requiring: .verb(.negative),
            after: [
                .verb, .potentialVerb, .iru, .shimau, .oku, .miru, .become,
                .make, .go, .come, .give, .receive, .favor, .attempt,
                .ability, .excess
            ]
        ),
        // The negative of 書いてある is 書いてない, not 書いてあらない, so
        // the forms that lead to a negative are left out
        ConnectionRule(
            .aru, "aru", "ある", .verb(.godan), requiring: .verb(.te),
            after: [.verb, .oku],
            without: [.negative, .beforeZu, .volitional]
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

    /// Words for something done on purpose, which ことができる and ことにする
    /// follow
    private static let actions: Set<ConnectionStep> = [
        .verb, .iru, .shimau, .oku, .miru, .go, .come, .give, .receive, .make
    ]

    private static let supplementaryRules: [ConnectionRule] = [
        ConnectionRule(
            .go, "iku", "いく", .verb(.godanIku), requiring: .verb(.te),
            after: [.verb, .become, .make], isSupplementary: true
        ),
        ConnectionRule(
            .come, "kuru", "くる", .verb(.kuru), requiring: .verb(.te),
            after: [.verb, .potentialVerb, .become, .make],
            isSupplementary: true
        ),
        ConnectionRule(
            .give, "ageru", "あげる", .verb(.ichidan), requiring: .verb(.te),
            after: [.verb, .oku, .miru, .make], isSupplementary: true
        ),
        ConnectionRule(
            .receive, "morau", "もらう", .verb(.godan), requiring: .verb(.te),
            after: [.verb, .iru, .oku, .miru, .become, .make, .come],
            isSupplementary: true
        ),
        ConnectionRule(
            .favor, "kureru", "くれる", .verb(.ichidan), requiring: .verb(.te),
            after: [
                .verb, .iru, .shimau, .oku, .miru, .become, .make, .come
            ],
            isSupplementary: true
        ),
        ConnectionRule(
            .attempt, "tosuru", "とする", .verb(.suru),
            requiring: .verb(.volitional),
            after: actions.union([.become]).subtracting([.iru]),
            isSupplementary: true
        ),
        ConnectionRule(
            .ability, "kotogadekiru", "ことができる", .verb(.ichidan),
            requiring: .verb(.terminal), after: actions.union([.become]),
            isSupplementary: true
        ),
        ConnectionRule(
            .become, "youninaru", "ようになる", .verb(.godan),
            requiring: .verb(.terminal),
            after: actions.union([.potentialVerb, .favor, .ability]),
            isSupplementary: true
        ),
        ConnectionRule(
            .become, "youninaru", "ようになる", .verb(.godan),
            requiring: .adjective(.terminal), after: [.negation],
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "younisuru", "ようにする", .verb(.suru),
            requiring: .verb(.terminal),
            after: actions.union([.potentialVerb, .become, .ability]),
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "younisuru", "ようにする", .verb(.suru),
            requiring: .adjective(.terminal), after: [.negation],
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "kotonisuru", "ことにする", .verb(.suru),
            requiring: .verb(.terminal), after: actions,
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "kotonisuru", "ことにする", .verb(.suru),
            requiring: .verb(.past), after: actions.union([.become]),
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "kotonisuru", "ことにする", .verb(.suru),
            requiring: .adjective(.terminal), after: [.negation],
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "kotonisuru", "ことにする", .verb(.suru),
            requiring: .adjective(.past), after: [.negation],
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "suru", "する", .verb(.suru),
            requiring: .adjective(.adverbial), after: [.adjective, .ease],
            isSupplementary: true
        ),
        ConnectionRule(
            .excess, "sugiru", "過ぎる", .verb(.ichidan),
            requiring: .adjective(.excessStem),
            after: [.adjective, .ease, .negation], isSupplementary: true
        ),
        ConnectionRule(
            .excess, "sugiru", "過ぎる", .verb(.ichidan),
            requiring: .nominal, after: [.naAdjective], isSupplementary: true
        ),
        ConnectionRule(
            .become, "ninaru", "になる", .verb(.godan),
            requiring: .nominal, after: [.noun, .naAdjective],
            isSupplementary: true
        ),
        ConnectionRule(
            .make, "nisuru", "にする", .verb(.suru),
            requiring: .nominal, after: [.noun, .naAdjective],
            isSupplementary: true
        )
    ]
}

/// An expression that closes a candidate after one form of its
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
    /// The words, in the form asked for, that take the expression; nil
    /// takes every word
    let surfaces: Set<String>?
    /// Candidates closed by the expression come after those the other
    /// expressions and particles give for the same reading
    private let isSupplementary: Bool

    private init(
        _ readingSuffix: String,
        _ surfaceSuffix: String,
        form requiredForm: ConnectableForm,
        derivedOnly: Bool = false,
        maximumCost: Int? = nil,
        classes: Set<VerbConjugationClass>? = nil,
        steps: Set<ConnectionStep>? = nil,
        surfaces: Set<String>? = nil,
        isSupplementary: Bool = false
    ) {
        self.requiredForm = requiredForm
        self.readingSuffix = readingSuffix
        self.surfaceSuffix = surfaceSuffix
        self.derivedOnly = derivedOnly
        self.maximumCost = maximumCost
        self.classes = classes
        self.steps = steps
        self.surfaces = surfaces
        self.isSupplementary = isSupplementary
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

    func allows<Base>(_ word: ConnectedForm<Base>) -> Bool {
        (maximumCost.map { word.classCost < $0 } ?? true)
            && (classes.map { allowed in
                guard case let .verb(value) = word.wordClass else { return false }
                return allowed.contains(value)
            } ?? true)
            && (steps.map { allowed in
                word.steps.last.map(allowed.contains) ?? false
            } ?? true)
            && (surfaces?.contains(word.surface) ?? true)
            && !(derivedOnly && word.isDictionaryVerb)
            // 書いてき reads like the noun 快適 and closes no phrase
            && !(isBareContinuative && word.steps.last == .come)
    }

    /// Whether the candidate gives way to every other one of the reading,
    /// so the order of those does not change
    func isSupplementary<Base>(after word: ConnectedForm<Base>) -> Bool {
        if word.isSupplementary || isSupplementary { return true }
        // 書いてある itself keeps the place of the plain verb forms
        return word.steps.last == .aru
            && !(readingSuffix.isEmpty && requiredForm == .verb(.terminal))
    }

    var isBareContinuative: Bool {
        readingSuffix.isEmpty && requiredForm == .verb(.continuative)
    }

    static let all = verbExpressions + adjectiveExpressions
        + supplementaryExpressions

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
        FollowingExpression("hanaranai", "はならない", requiring: .te)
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

    /// A form of a predicate that expressions follow, with the words that
    /// may end in it
    private enum Predicate {
        case verb
        case verbPast
        case negative
        case negativePast
        /// 高い and 読みたい
        case adjective
        /// 読みやすい and 読んでほしい
        case closedAdjective
        case adjectivePast

        var form: ConnectableForm {
            switch self {
            case .verb: .verb(.terminal)
            case .verbPast: .verb(.past)
            case .negative, .adjective, .closedAdjective: .adjective(.terminal)
            case .negativePast, .adjectivePast: .adjective(.past)
            }
        }

        var steps: Set<ConnectionStep>? {
            switch self {
            case .verb, .verbPast: nil
            case .negative, .negativePast: [.negation]
            case .adjective: [.adjective, .desire]
            case .closedAdjective: FollowingExpression.closedAdjectives
            case .adjectivePast:
                FollowingExpression.closedAdjectives
                    .union([.adjective, .desire])
            }
        }
    }

    /// The predicates each expression follows; the pairs in the tables
    /// above are not repeated here
    private static let predicateExpressions: [
        (reading: String, surface: String, predicates: [Predicate])
    ] = [
        ("made", "まで", [.verb]),
        ("madeni", "までに", [.verb]),
        ("maeni", "前に", [.verb]),
        ("aida", "間", [.verb]),
        ("sai", "際", [.verb, .verbPast]),
        ("toki", "とき", [.verb, .verbPast]),
        ("nara", "なら", [
            .verb, .verbPast, .negative, .negativePast, .adjective,
            .closedAdjective, .adjectivePast
        ]),
        ("kagiri", "限り", [.verb, .negative]),
        ("to", "と", [.verb]),
        ("karaniha", "からには", [.verb]),
        ("shi", "し", [.verb]),
        ("tame", "ため", [.verb, .negative, .negativePast]),
        ("tameni", "ために", [.verb]),
        ("youni", "ように", [.verb]),
        ("ga", "が", [.verb, .verbPast]),
        ("noni", "のに", [
            .verb, .verbPast, .negative, .negativePast, .adjective,
            .closedAdjective, .adjectivePast
        ]),
        ("koto", "こと", [.verb, .verbPast, .negative, .negativePast]),
        ("mono", "もの", [.verb]),
        ("no", "の", [.verb, .verbPast]),
        ("tokoro", "ところ", [.verb, .verbPast]),
        ("hodo", "ほど", [.verb, .adjective, .closedAdjective]),
        ("dake", "だけ", [.verb]),
        ("bakari", "ばかり", [.verb, .verbPast]),
        ("shika", "しか", [.verb]),
        ("shikanai", "しかない", [.verb]),
        ("hazu", "はず", [.verb, .verbPast, .negative, .negativePast]),
        ("hazuganai", "はずがない", [.verb]),
        ("wake", "わけ", [.verb, .verbPast, .negative, .negativePast]),
        ("wakedehanai", "わけではない", [.verb]),
        ("darou", "だろう", [.verb, .verbPast, .negative, .negativePast]),
        ("kamoshirenai", "かもしれない", [
            .verbPast, .negative, .negativePast, .adjective, .adjectivePast
        ]),
        ("tsumori", "つもり", [.verb]),
        ("yotei", "予定", [.verb]),
        ("rashii", "らしい", [
            .verb, .verbPast, .adjective, .closedAdjective, .adjectivePast
        ]),
        ("mitai", "みたい", [
            .verb, .verbPast, .adjective, .closedAdjective, .adjectivePast
        ]),
        // Hearsay, unlike the そう and そうだ after a 連用形 or a stem
        ("souda", "そうだ", [
            .verb, .verbPast, .adjective, .closedAdjective, .adjectivePast
        ]),
        ("you", "よう", [.verb]),
        ("youda", "ようだ", [.verb, .verbPast]),
        ("uede", "上で", [.verb, .verbPast]),
        ("hitsuyouhanai", "必要はない", [.verb]),
        ("osoregaaru", "おそれがある", [.verb]),
        ("nichigainai", "に違いない", [.verb]),
        ("nisuginai", "に過ぎない", [.verbPast]),
        ("ato", "後", [.verbPast]),
        ("atode", "後で", [.verbPast]),
        ("atoni", "後に", [.verbPast]),
        ("jitende", "時点で", [.verbPast]),
        ("ijou", "以上", [.verbPast]),
        ("monono", "ものの", [.verbPast]),
        ("tohaie", "とはいえ", [.verbPast]),
        ("nishitemo", "にしても", [.verbPast]),
        ("kara", "から", [
            .verbPast, .negative, .negativePast, .adjective, .adjectivePast
        ]),
        ("node", "ので", [
            .verbPast, .negative, .negativePast, .adjective, .adjectivePast
        ]),
        ("kedo", "けど", [
            .verbPast, .negative, .negativePast, .adjective, .adjectivePast
        ]),
        ("keredo", "けれど", [
            .verbPast, .negative, .negativePast, .adjective, .adjectivePast
        ]),
        ("uchini", "うちに", [.negative]),
        ("mama", "まま", [.negative])
    ]

    /// 〜み is made from few adjectives, so their stems are listed
    private static let stemsTakingMi: Set<String> = [
        "高", "深", "重", "厚", "強", "弱", "痛", "甘", "苦", "旨", "丸",
        "赤", "青", "黒", "温か", "暖か", "悲し", "楽し", "苦し", "親し",
        "面白", "明る"
    ]

    private static let supplementaryExpressions: [FollowingExpression] =
        followingPredicates + followingOtherForms + appearance

    private static let followingPredicates: [FollowingExpression] =
        predicateExpressions.flatMap { reading, surface, predicates in
            predicates.map {
                FollowingExpression(
                    reading, surface, form: $0.form, steps: $0.steps,
                    isSupplementary: true
                )
            }
        }

    private static let followingOtherForms: [FollowingExpression] = [
        FollowingExpression(
            "beku", "べく", form: .verb(.beforeBeki), isSupplementary: true
        ),
        FollowingExpression(
            "tsutsu", "つつ", form: .verb(.continuative), isSupplementary: true
        ),
        FollowingExpression(
            "kudasai", "ください", form: .verb(.te),
            steps: [
                .verb, .iru, .shimau, .oku, .miru, .become, .make, .go, .come,
                .give, .receive
            ],
            isSupplementary: true
        ),
        FollowingExpression(
            "moyoi", "もよい", form: .verb(.te), isSupplementary: true
        ),
        FollowingExpression(
            "moyoi", "もよい", form: .adjective(.te), steps: [.negation],
            isSupplementary: true
        ),
        FollowingExpression(
            "haikenai", "はいけない", form: .adjective(.te),
            steps: [.negation], isSupplementary: true
        ),
        FollowingExpression(
            "sa", "さ", form: .adjective(.stem),
            steps: [.adjective, .desire, .ease], isSupplementary: true
        ),
        FollowingExpression(
            "mi", "み", form: .adjective(.stem), steps: [.adjective],
            surfaces: stemsTakingMi, isSupplementary: true
        )
    ]

    /// そう and そうだ for how something looks
    private static let appearance: [FollowingExpression] = [
        ("sou", "そう"), ("souda", "そうだ")
    ].flatMap { reading, surface in
        [
            FollowingExpression(
                reading, surface, form: .verb(.continuative),
                maximumCost: commonVerbCost, isSupplementary: true
            ),
            // Verbs made with する are long enough to tell from the nouns
            // ending in `-sou`
            FollowingExpression(
                reading, surface, form: .verb(.continuative),
                classes: [.suru], isSupplementary: true
            ),
            FollowingExpression(
                reading, surface, form: .adjective(.appearanceStem),
                steps: [.adjective, .desire, .negation, .ease, .request],
                isSupplementary: true
            )
        ]
    }
}

/// A word in the form a rule or expression asked for, with the dictionary
/// word and the rules that made it
///
/// `Base` identifies the dictionary word: the base form of an inflection,
/// or a noun or na-adjective stem, which is no base form
struct ConnectedForm<Base: Sendable>: Sendable {
    let surface: String
    let wordClass: ConnectedWordClass
    /// Orders the candidates; lower comes first
    let cost: Int
    /// The cost a condition on common verbs looks at
    let classCost: Int
    let base: Base
    let steps: [ConnectionStep]
    /// A verb taken from the dictionary as it is
    let isDictionaryVerb: Bool
    /// Orders candidates of the same cost by how they are made
    let stage: Int
    /// Made with a supplementary rule
    let isSupplementary: Bool
}

/// Finds the words that take one form for a reading, by reading the rules
/// off its end and looking up what remains
///
/// Every rule removes its own reading, and only registered pairs of rules
/// are joined up to `ConnectionRule.maximumSteps`, so the search ends.
/// Results are kept for one conversion by reading, form, and rules left
struct ConnectionSearch<Base: Sendable> {
    private struct RootKey: Hashable {
        let reading: String
        let form: ConnectableForm
    }

    private struct Key: Hashable {
        let root: RootKey
        let remainingSteps: Int
    }

    /// The dictionary words whose given form has the given reading
    private let roots: (String, ConnectableForm) -> [ConnectedForm<Base>]
    private var rootCache: [RootKey: [ConnectedForm<Base>]] = [:]
    private var cache: [Key: [ConnectedForm<Base>]] = [:]

    init(roots: @escaping (String, ConnectableForm) -> [ConnectedForm<Base>]) {
        self.roots = roots
    }

    /// Every candidate of the whole input, one for each expression and
    /// word that gives it
    mutating func matches(
        for reading: String
    ) -> [(expression: FollowingExpression, word: ConnectedForm<Base>)] {
        var result: [(FollowingExpression, ConnectedForm<Base>)] = []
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
    ) -> [ConnectedForm<Base>] {
        guard !reading.isEmpty else { return [] }
        let rootKey = RootKey(reading: reading, form: form)
        let key = Key(root: rootKey, remainingSteps: remainingSteps)
        if let cached = cache[key] { return cached }
        var result: [ConnectedForm<Base>]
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
                            && rule.step != .aru
                            ? VerbConjugationCandidateGenerator.auxiliaryStage
                            : preceding.stage,
                        isSupplementary: preceding.isSupplementary
                            || rule.isSupplementary
                    ))
                }
            }
        }
        cache[key] = result
        return result
    }
}
