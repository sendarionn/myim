public struct JapaneseAdjectiveInflectionCandidateGenerator: Sendable {
    /// The い its inflections replace
    private static let basicEnding = AdjectiveForm.terminal.ending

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
        guard limit > 0 else { return [] }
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
                )
            )
        }.sorted {
            if $0.isPlain != $1.isPlain { return $0.isPlain }
            let lengths = ($0.base.reading.count, $1.base.reading.count)
            if lengths.0 != lengths.1 { return lengths.0 < lengths.1 }
            return $0.offset < $1.offset
        }
        var order: [String] = []
        var basesByText: [String: [InflectionBaseIdentity]] = [:]
        for match in matches {
            if basesByText[match.text] == nil {
                guard order.count < limit else { continue }
                order.append(match.text)
            }
            if basesByText[match.text]?.contains(match.base) != true {
                basesByText[match.text, default: []].append(match.base)
            }
        }
        return order.map {
            GeneratedInflectionCandidate(text: $0, bases: basesByText[$0] ?? [])
        }
    }

    /// The dictionary adjectives whose given form has the given reading
    private func adjectiveForms(
        forming reading: String,
        as connectableForm: ConnectableForm
    ) -> [ConnectedForm] {
        guard case let .adjective(form) = connectableForm,
              reading.hasSuffix(form.ending.reading) else { return [] }
        let stem = reading.dropLast(form.ending.reading.count)
        guard !stem.isEmpty else { return [] }
        let basicReading = String(stem) + Self.basicEnding.reading
        // いい uses the よい series; do not derive it from ikereba or ikunai
        guard basicReading != "ii" else { return [] }
        return dictionary.surfaces(
            reading: basicReading,
            class: .iAdjective
        ).filter { $0.hasSuffix(Self.basicEnding.kana) }.map { surface in
            ConnectedForm(
                surface: surface.dropLast() + form.ending.kana,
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
                stage: 0
            )
        }
    }

    /// An inflection of the adjective itself or of its くない, or one of
    /// くなくなる and くなくなった; 高くなる and others that go on
    /// conjugating come after these
    private static func isPlain(
        _ word: ConnectedForm,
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
