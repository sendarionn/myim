/// A verb joined after the 連用形 of another, as 終わる in し終わる; the
/// compound conjugates as the joined verb does, so し終わった follows the
/// godan 終わる and し始めた the ichidan 始める
struct CompoundVerbRule: Sendable {
    /// The form of the verb before it
    static let requiredForm = VerbConjugationForm.continuative

    let reading: String
    let surface: String
    let conjugationClass: VerbConjugationClass
    /// Joined only after common verbs, for verbs such as 込む and 合う whose
    /// meaning limits what they follow
    let commonHeadsOnly: Bool
    /// Added to the cost of the verb before it, so these combinations come
    /// after the more usual ones
    let costPenalty: Int
    /// Follows the bare する, as in し過ぎる; し上げる and し込む read like
    /// 仕上げる and 仕込む and are not offered
    let followsSuru: Bool
    /// The base forms of the verbs joined, for a verb that follows few of
    /// them; nil joins every verb the other conditions allow
    let heads: Set<String>?
    /// Placed after the other candidates of the reading, and left out for
    /// a compound the verb table has itself, as 繰り返す
    let isSupplementary: Bool
    /// The 受身 and 使役 verbs joined besides the dictionary ones
    let derivedHeads: DerivedHeads
    /// Takes 受身, 可能, 使役, and 使役受身, as 書き続けられる does; left out
    /// for verbs such as 過ぎる that do not take them naturally
    let takesVoice: Bool

    enum DerivedHeads: Sendable {
        case none
        /// 使役 and 使役受身, as in 読ませ直す
        case causative
        /// 受身 too, as in 呼ばれ続ける
        case all
    }

    init(
        _ reading: String,
        _ surface: String,
        _ conjugationClass: VerbConjugationClass,
        commonHeadsOnly: Bool = false,
        costPenalty: Int = 0,
        followsSuru: Bool = true,
        heads: Set<String>? = nil,
        isSupplementary: Bool = false,
        derivedHeads: DerivedHeads = .none,
        takesVoice: Bool = true
    ) {
        self.reading = reading
        self.surface = surface
        self.conjugationClass = conjugationClass
        self.commonHeadsOnly = commonHeadsOnly
        self.costPenalty = costPenalty
        self.followsSuru = followsSuru
        self.heads = heads
        self.isSupplementary = isSupplementary
        self.derivedHeads = derivedHeads
        self.takesVoice = takesVoice
    }

    /// Cost added to the combinations that follow fewer verbs naturally
    static let narrowPenalty = 4500

    static let all: [CompoundVerbRule] = [
        CompoundVerbRule("tsuzukeru", "続ける", .ichidan, derivedHeads: .all),
        CompoundVerbRule("owaru", "終わる", .godan, derivedHeads: .all),
        CompoundVerbRule("oeru", "終える", .ichidan, derivedHeads: .causative),
        CompoundVerbRule("hajimeru", "始める", .ichidan, derivedHeads: .all),
        CompoundVerbRule("naosu", "直す", .godan, derivedHeads: .causative),
        CompoundVerbRule("kiru", "切る", .godan, derivedHeads: .causative),
        CompoundVerbRule(
            "wasureru", "忘れる", .ichidan, derivedHeads: .causative
        ),
        CompoundVerbRule(
            "kakeru", "かける", .ichidan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false, derivedHeads: .all
        ),
        CompoundVerbRule(
            "sugiru", "過ぎる", .ichidan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            derivedHeads: .all, takesVoice: false
        ),
        CompoundVerbRule(
            "dasu", "出す", .godan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false, derivedHeads: .all
        ),
        CompoundVerbRule(
            "komu", "込む", .godan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false
        ),
        CompoundVerbRule(
            "au", "合う", .godan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false
        ),
        CompoundVerbRule(
            "nuku", "抜く", .godan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false
        ),
        CompoundVerbRule(
            "ageru", "上げる", .ichidan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false
        ),
        CompoundVerbRule(
            "kaesu", "返す", .godan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false,
            heads: [
                "読む", "書く", "見る", "聞く", "聴く", "言う", "問う", "思う",
                "笑う", "打つ", "撃つ", "突く", "押す", "引く", "殴る", "蹴る",
                "投げる", "送る", "取る", "折る", "塗る", "掘る"
            ],
            isSupplementary: true
        ),
        CompoundVerbRule(
            "tariru", "足りる", .ichidan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false,
            heads: [
                "食べる", "飲む", "寝る", "眠る", "遊ぶ", "言う", "話す", "語る",
                "読む", "書く", "見る", "聞く", "学ぶ"
            ],
            isSupplementary: true, takesVoice: false
        ),
        CompoundVerbRule(
            "togeru", "遂げる", .ichidan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            followsSuru: false, heads: ["成す", "為す", "添う"],
            isSupplementary: true
        ),
        CompoundVerbRule(
            "sokonau", "損なう", .godan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            isSupplementary: true, takesVoice: false
        ),
        CompoundVerbRule(
            "sobireru", "そびれる", .ichidan,
            commonHeadsOnly: true, costPenalty: narrowPenalty,
            isSupplementary: true, takesVoice: false
        )
    ]
}
