public struct JapaneseAdjectiveInflectionCandidateGenerator: Sendable {
    /// The い its inflections replace
    private static let basicEnding = AdjectiveForm.terminal.ending()

    /// The part of a basic form its inflections keep, such as 早 and `haya`
    /// of 早い
    static func stem(
        reading: String,
        surface: String
    ) -> (reading: String, surface: String)? {
        guard reading.hasSuffix(basicEnding.reading),
              surface.hasSuffix(basicEnding.kana) else { return nil }
        return (
            String(reading.dropLast(basicEnding.reading.count)),
            String(surface.dropLast(basicEnding.kana.count))
        )
    }

    private let dictionary: JapaneseAdjectiveDictionary

    public init(dictionary: JapaneseAdjectiveDictionary = .init()) {
        self.dictionary = dictionary
    }

    public func candidates(for input: String, limit: Int = 16) -> [String] {
        generatedCandidates(for: input, limit: limit).map(\.text)
    }

    public func generatedCandidates(
        for input: String,
        limit: Int = 16
    ) -> [GeneratedInflectionCandidate] {
        let groups = candidateGroups(for: input, limit: limit)
        return groups.inflections + groups.supplementary
    }

    /// The candidates of supplementary rules and expressions, such as
    /// 高くする and 高そう, are `supplementary`, which follow every other
    /// candidate; the limit covers both groups
    func candidateGroups(
        for input: String,
        limit: Int = 16
    ) -> (
        inflections: [GeneratedInflectionCandidate],
        supplementary: [GeneratedInflectionCandidate]
    ) {
        guard limit > 0 else { return ([], []) }
        let input = RomajiCanonicalizer.canonicalInput(from: input)
        var search = ConnectionSearch(roots: adjectiveForms)
        // The plain inflections come first, then those joined to more
        // words; a shorter basic form has the longer inflection and leads
        let matches = search.matches(for: input).enumerated().map {
            (
                offset: $0.offset,
                text: $0.element.word.surface
                    + $0.element.expression.surfaceSuffix,
                base: $0.element.word.base,
                isPlain: Self.isPlain(
                    $0.element.word,
                    before: $0.element.expression
                ),
                isSupplementary: $0.element.expression
                    .isSupplementary(after: $0.element.word)
            )
        }.sorted {
            if $0.isSupplementary != $1.isSupplementary {
                return !$0.isSupplementary
            }
            if $0.isPlain != $1.isPlain { return $0.isPlain }
            let lengths = ($0.base.reading.count, $1.base.reading.count)
            if lengths.0 != lengths.1 { return lengths.0 < lengths.1 }
            return $0.offset < $1.offset
        }
        var order: [String] = []
        var basesByText: [String: [InflectionBaseIdentity]] = [:]
        var supplementary = Set<String>()
        for match in matches {
            if basesByText[match.text] == nil {
                guard order.count < limit else { continue }
                order.append(match.text)
                if match.isSupplementary { supplementary.insert(match.text) }
            } else if match.isSupplementary,
                      !supplementary.contains(match.text) {
                continue
            }
            if basesByText[match.text]?.contains(match.base) != true {
                basesByText[match.text, default: []].append(match.base)
            }
        }
        func candidates(_ texts: [String]) -> [GeneratedInflectionCandidate] {
            texts.map {
                GeneratedInflectionCandidate(
                    text: $0, bases: basesByText[$0] ?? []
                )
            }
        }
        return (
            candidates(order.filter { !supplementary.contains($0) }),
            candidates(order.filter { supplementary.contains($0) })
        )
    }

    /// The dictionary adjectives whose given form has the given reading
    private func adjectiveForms(
        forming reading: String,
        as connectableForm: ConnectableForm
    ) -> [ConnectedForm<InflectionBaseIdentity>] {
        guard case let .adjective(form) = connectableForm else { return [] }
        // よい and ない take さ in some stem forms, so a reading ending in
        // it is tried both ways
        var endings = [form.ending()]
        for variety in [AdjectiveVariety.yoi, .nai] {
            let ending = form.ending(for: variety)
            if !endings.contains(where: { $0 == ending }) {
                endings.append(ending)
            }
        }
        return endings.flatMap {
            adjectiveForms(forming: reading, as: form, ending: $0)
        }
    }

    private func adjectiveForms(
        forming reading: String,
        as form: AdjectiveForm,
        ending: (reading: String, kana: String)
    ) -> [ConnectedForm<InflectionBaseIdentity>] {
        guard reading.hasSuffix(ending.reading) else { return [] }
        let stem = reading.dropLast(ending.reading.count)
        guard !stem.isEmpty else { return [] }
        let basicReading = String(stem) + Self.basicEnding.reading
        // いい uses the よい series; do not derive it from ikereba or ikunai
        guard basicReading != "ii" else { return [] }
        return dictionary.surfaces(
            reading: basicReading,
            class: .iAdjective
        ).filter { surface in
            guard surface.hasSuffix(Self.basicEnding.kana) else { return false }
            let variety = AdjectiveVariety(
                reading: basicReading,
                surface: surface
            )
            return form.ending(for: variety) == ending
                && !(form.isStem && Self.endsInIi(
                    reading: basicReading,
                    surface: surface
                ))
        }.map { surface in
            ConnectedForm(
                surface: surface.dropLast() + ending.kana,
                wordClass: .iAdjective,
                cost: 0,
                classCost: 0,
                base: InflectionBaseIdentity(
                    kind: .adjective,
                    reading: basicReading,
                    surface: surface,
                    inflectionType: JapaneseAdjectiveClass.iAdjective.rawValue
                ),
                steps: [.adjective],
                isDictionaryVerb: false,
                stage: 0,
                isSupplementary: false
            )
        }
    }

    /// Words made with いい, such as かっこいい and 気持ち良い read as
    /// `kimochiii`, whose stem forms follow the よい series
    private static func endsInIi(reading: String, surface: String) -> Bool {
        reading.hasSuffix("ii")
            && (surface.hasSuffix("良い")
                || (surface.hasSuffix("いい") && !surface.hasSuffix("わいい")))
    }

    /// An inflection of the adjective itself or of its くない, or one of
    /// くなくなる and くなくなった; 高くなる and others that go on
    /// conjugating come after these
    private static func isPlain(
        _ word: ConnectedForm<InflectionBaseIdentity>,
        before expression: FollowingExpression
    ) -> Bool {
        switch word.steps {
        case [.adjective]:
            true
        case [.adjective, .negation]:
            ["", "ba"].contains(expression.readingSuffix)
        case [.adjective, .negation, .become]:
            expression.readingSuffix.isEmpty
                && [.verb(.terminal), .verb(.past)].contains(
                    expression.requiredForm
                )
        default:
            false
        }
    }
}
