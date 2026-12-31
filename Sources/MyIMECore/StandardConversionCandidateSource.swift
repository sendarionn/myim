public struct StandardConversionCandidateContext: Sendable {
    public let input: String
    public let conversionReading: String
    public let javaScriptCandidates: [JavaScriptExtensionCandidate]
    public let englishCandidates: [String]
    /// English words for the Japanese reading
    public let japaneseEnglishCandidates: [String]
    public let selectionHistory: CandidateSelectionHistory
    public let contextualCandidates: [String]
    public let learningEnabled: Bool
    /// Only words that read exactly as typed, from the dictionaries and
    /// their inflections and compositions, as an SKK conversion asks; no
    /// completions, English, numbers or predictions
    public let exactReadingOnly: Bool

    public init(
        input: String,
        conversionReading: String,
        javaScriptCandidates: [JavaScriptExtensionCandidate] = [],
        englishCandidates: [String] = [],
        japaneseEnglishCandidates: [String] = [],
        selectionHistory: CandidateSelectionHistory =
            CandidateSelectionHistory(),
        contextualCandidates: [String] = [],
        learningEnabled: Bool = true,
        exactReadingOnly: Bool = false
    ) {
        self.input = input
        self.conversionReading = conversionReading
        self.javaScriptCandidates = javaScriptCandidates
        self.englishCandidates = englishCandidates
        self.japaneseEnglishCandidates = japaneseEnglishCandidates
        self.selectionHistory = selectionHistory
        self.contextualCandidates = contextualCandidates
        self.learningEnabled = learningEnabled
        self.exactReadingOnly = exactReadingOnly
    }
}

public struct StandardConversionCandidateSource: Sendable {
    private let userEngine: LayeredConversionEngine
    private let importedEngine: LayeredConversionEngine
    private let basicEngine: ConversionEngine
    private let symbolEngine: ConversionEngine
    private let systemEngine: IndexedDictionaryEngine
    private let deferredSystemCandidates: DeferredSystemCandidates
    private let verbConjugations: VerbConjugationDictionary
    private let adjectiveDictionary: JapaneseAdjectiveDictionary
    private let adjectiveInflectionGenerator:
        JapaneseAdjectiveInflectionCandidateGenerator
    private let verbConjugationGenerator: VerbConjugationCandidateGenerator
    private let verbInflectionGenerator: VerbInflectionCandidateGenerator
    private let maximumSystemPrefixCandidates: Int
    private let romajiConverter = RomajiConverter()

    /// `userEngine` holds only the user's own registrations so that bulk
    /// imported dictionaries do not share their priority
    public init(
        userEngine: LayeredConversionEngine,
        importedEngine: LayeredConversionEngine,
        basicEngine: ConversionEngine,
        symbolEngine: ConversionEngine,
        systemEngine: IndexedDictionaryEngine,
        verbInflectionGenerator: VerbInflectionCandidateGenerator,
        deferredSystemCandidates: DeferredSystemCandidates =
            DeferredSystemCandidates(),
        verbConjugations: VerbConjugationDictionary =
            VerbConjugationDictionary(),
        adjectiveDictionary: JapaneseAdjectiveDictionary =
            JapaneseAdjectiveDictionary(),
        maximumSystemPrefixCandidates: Int = 2048
    ) {
        self.userEngine = userEngine
        self.importedEngine = importedEngine
        self.basicEngine = basicEngine
        self.symbolEngine = symbolEngine
        self.systemEngine = systemEngine
        self.deferredSystemCandidates = deferredSystemCandidates
        self.verbConjugations = verbConjugations
        self.adjectiveDictionary = adjectiveDictionary
        adjectiveInflectionGenerator =
            JapaneseAdjectiveInflectionCandidateGenerator(
                dictionary: adjectiveDictionary
            )
        verbConjugationGenerator = VerbConjugationCandidateGenerator(
            dictionary: verbConjugations
        )
        self.verbInflectionGenerator = verbInflectionGenerator
        self.maximumSystemPrefixCandidates = maximumSystemPrefixCandidates
    }

    public func candidates(
        for context: StandardConversionCandidateContext
    ) -> [Candidate] {
        let candidates = assembledCandidates(for: context)
        // A time is committed as typed without choosing a candidate, so
        // only its formats are offered
        guard TimeShapedInput.matches(context.input) else { return candidates }
        return candidates.filter { $0.storageText != context.input }
    }

    /// Learned words of ASCII letters and digits alone that begin with the
    /// input in any case, as `ChatGPT` for `chatg`, from the user
    /// dictionary, where learning registers them, and the selection
    /// history: the exact ones first, then the completions, each in their
    /// existing order. An SKK conversion offers them after its Japanese
    /// candidates, which leave out completions and read a capital in them
    /// as okurigana
    public func learnedAlphanumericCandidates(
        for context: StandardConversionCandidateContext
    ) -> [Candidate] {
        let typed = context.input.lowercased()
        guard !typed.isEmpty else { return [] }
        func matches(_ candidate: String) -> Bool {
            UnselectedInputLearningPolicy.isASCIIAlphanumeric(candidate)
                && candidate.lowercased().hasPrefix(typed)
        }
        let lookupReadings = RomajiCanonicalizer.dictionaryLookupInputs(
            from: context.conversionReading
        )
        let user = mergedGroups(
            readings: RomajiCanonicalizer.legacyLongVowelLookupInputs(
                from: UserDictionaryLookupReading.resolve(
                    conversionReading: context.conversionReading,
                    originalInput: context.input
                )
            ),
            lookup: { userEngine.candidateGroups(matching: $0) }
        )
        let history = context.selectionHistory.candidates(for: lookupReadings)
        let completions = context.selectionHistory.completions(
            for: context.conversionReading,
            limit: 8,
            including: matches
        )
        func make(_ values: [String], source: CandidateSourceKind) -> [Candidate] {
            values.filter(matches).map {
                Candidate(storageText: $0, source: source, reading: context.conversionReading)
            }
        }
        return make(user.exact, source: .userDictionary)
            + make(history, source: .selectionHistory)
            + make(completions, source: .selectionHistory)
            + make(user.prefix, source: .userDictionary)
    }

    private func assembledCandidates(
        for context: StandardConversionCandidateContext
    ) -> [Candidate] {
        let lookupReadings = RomajiCanonicalizer.dictionaryLookupInputs(
            from: context.conversionReading
        )
        let userLookupReadings = RomajiCanonicalizer.legacyLongVowelLookupInputs(
            from: UserDictionaryLookupReading.resolve(
                conversionReading: context.conversionReading,
                originalInput: context.input
            )
        )
        let notationPreservingReadings = RomajiCanonicalizer
            .longVowelNotationPreservingLookupInputs(
                from: context.conversionReading
            )
        let notationPreservingUserReadings = RomajiCanonicalizer
            .longVowelNotationPreservingLookupInputs(
                from: UserDictionaryLookupReading.resolve(
                    conversionReading: context.conversionReading,
                    originalInput: context.input
                )
            )
        let user = mergedGroups(
            readings: userLookupReadings,
            lookup: { userEngine.candidateGroups(matching: $0) }
        )
        let imported = importedGroups(
            readings: lookupReadings,
            spellings: userLookupReadings
        )
        let basic = mergedGroups(
            readings: lookupReadings,
            lookup: { basicEngine.candidateGroups(matching: $0) }
        )
        let symbols = mergedGroups(
            readings: lookupReadings,
            lookup: { symbolEngine.candidateGroups(matching: $0) }
        )
        let system = mergedGroups(readings: lookupReadings) {
            systemEngine.candidateGroups(
                matching: $0,
                limit: maximumSystemPrefixCandidates
            )
        }
        let longVowelNotationProtectedCandidates = Set(
            mergedGroups(
                readings: notationPreservingUserReadings,
                lookup: { userEngine.candidateGroups(matching: $0) }
            ).all
            + mergedCandidates(
                readings: notationPreservingReadings,
                lookup: symbolEngine.candidates
            )
            + mergedCandidates(
                readings: notationPreservingReadings,
                lookup: basicEngine.candidates
            )
            + mergedCandidates(
                readings: notationPreservingReadings,
                lookup: systemEngine.candidates
            )
            + importedGroups(
                readings: notationPreservingReadings,
                spellings: []
            ).reading.exact
        )
        let deferredSystemExact = system.exact.filter { candidate in
            lookupReadings.contains {
                deferredSystemCandidates.contains(
                    reading: RomajiCanonicalizer.canonicalInput(from: $0),
                    candidate: candidate
                )
            }
        }
        // Exact words for an `n` read as ん, such as 順位 for `juni`, follow
        // every exact word of the reading as typed; prefixes and
        // compositions keep to the reading as typed
        let moraicNExact = mergedCandidates(
            readings: RomajiCanonicalizer.moraicNBeforeVowelLookupInputs(
                from: context.conversionReading
            ),
            lookup: { reading in
                userEngine.candidates(for: reading)
                    + basicEngine.candidates(for: reading)
                    + systemEngine.candidates(for: reading)
            }
        )
        let particleCompositions = particleCompositions(
            for: context.conversionReading
        )
        let particles = particleCompositions.map(\.text)
        // The word each composition is made from, to find the user's
        // registration it came from
        var particleBases: [String: [CandidateBaseWord]] = [:]
        for composition in particleCompositions {
            let word = CandidateBaseWord(reading: composition.baseReading, surface: composition.base)
            if particleBases[composition.text]?.contains(word) != true {
                particleBases[composition.text, default: []].append(word)
            }
        }
        let fullReadingRanks = recencyRanks(
            for: context.conversionReading,
            history: context.selectionHistory,
            learningEnabled: context.learningEnabled
        )
        var dynamicPreferenceRanks: [String: Int] = [:]
        if context.learningEnabled {
            for candidate in context.javaScriptCandidates {
                guard candidate.kind == .dynamicDateTime,
                      let preferenceID = candidate.preferenceID,
                      let rank = context.selectionHistory.ranks[preferenceID]
                else { continue }
                dynamicPreferenceRanks[candidate.value] = max(
                    dynamicPreferenceRanks[candidate.value] ?? 0,
                    rank
                )
            }
        }
        let combinedDirectRanks = fullReadingRanks.merging(
            dynamicPreferenceRanks,
            uniquingKeysWith: max
        )
        // The kana of `ny` read as ん + や行 follow those of the reading as
        // typed, so シンヤ is offered for `shinya` beside シニャ
        var kana: [String] = []
        let kanaReadings = [context.conversionReading]
            + [RomajiCanonicalizer.moraicNBeforeYKanaInput(
                from: context.conversionReading
            )].compactMap { $0 }
        for reading in kanaReadings {
            for value in [
                romajiConverter.hiragana(from: reading),
                romajiConverter.katakana(from: reading)
            ].compactMap({ $0 }) where !kana.contains(value) {
                kana.append(value)
            }
        }
        let caseCandidates = context.input == context.conversionReading
            ? EnglishCandidateCaseRestorer.caseCandidates(
                for: context.conversionReading
            )
            : []
        let (
            generatedVerbInflections,
            adjectiveInflections,
            knownSupplementaryInflections,
            extendedInflections
        ) = generatedInflections(
            for: context.conversionReading,
            lookupReadings: lookupReadings
        )
        let generatedVerbInflectionTexts = generatedVerbInflections.map(\.text)
        let adjectiveInflectionTexts = adjectiveInflections.map(\.text)
        let numericPrefixes = numericPrefixCandidates(
            for: context.conversionReading,
            history: context.selectionHistory,
            learningEnabled: context.learningEnabled
        )
        let exactDictionaryCandidates = user.exact
            + symbols.exact
            + basic.exact
            + system.exact
            + moraicNExact
            + imported.reading.exact
            + imported.spelling.exact
        // An extended inflection such as 書け that another source gives
        // already leaves that candidate and its origin as they are
        let givenTexts = Set(
            exactDictionaryCandidates + particles + numericPrefixes
        )
        let supplementaryInflections = knownSupplementaryInflections
            + extendedInflections.filter { !givenTexts.contains($0.text) }
        let supplementaryInflectionTexts = supplementaryInflections.map(\.text)
        let generatedParticles = JapaneseParticleCandidateGenerator
            .generatedOnlyCandidates(
                generated: particles,
                exactDictionaryCandidates: exactDictionaryCandidates
            )
        let generatedOnlyCandidates = Set(
            kana + numericPrefixes + generatedVerbInflectionTexts
                + adjectiveInflectionTexts + particles
                + supplementaryInflectionTexts
        ).subtracting(exactDictionaryCandidates)
        // Selection history changes ranking without reclassifying candidates
        // that are generated for the current input as whole-input exact matches
        let learnedExact = context.selectionHistory.candidates(
            for: lookupReadings
        ).filter {
            !generatedOnlyCandidates.contains($0)
        }
        // Particle compositions also follow the selection of their base
        // candidates before established full-input selection takes precedence
        let secondaryRanks = context.learningEnabled
            ? ParticleCompositionRanking.ranks(
                for: numericPrefixes + generatedVerbInflectionTexts
                    + adjectiveInflectionTexts + particles
                    + supplementaryInflectionTexts,
                compositions: particleCompositions,
                history: context.selectionHistory,
                compositionRanks: fullReadingRanks
            )
            : nil
        let exact = context.exactReadingOnly
        func unlessExact<Value>(_ values: [Value]) -> [Value] { exact ? [] : values }
        return CandidateAssembly().candidates(from: .init(
            reading: context.conversionReading,
            kana: kana,
            userExact: user.exact,
            learnedExact: learnedExact,
            dateTime: unlessExact(context.javaScriptCandidates.filter {
                $0.kind == .dynamicDateTime
            }),
            numericPrefix: unlessExact(numericPrefixes),
            javaScript: unlessExact(context.javaScriptCandidates.filter {
                $0.kind == .staticValue
            }.map(\.value)),
            supplementaryJavaScript: unlessExact(context.javaScriptCandidates.filter {
                $0.kind == .supplementary
            }.map(\.value)),
            symbolExact: symbols.exact,
            basicExact: basic.exact,
            systemExact: system.exact.filter {
                !deferredSystemExact.contains($0)
            } + moraicNExact,
            deferredSystemExact: deferredSystemExact,
            importedExact: imported.reading.exact,
            importedSpelling: unlessExact(imported.spelling.exact),
            inflection: [],
            generatedInflections: generatedVerbInflections,
            generatedAdjectiveInflections: adjectiveInflections,
            particle: particles,
            generatedParticles: generatedParticles,
            particleBases: particleBases,
            supplementaryInflections: supplementaryInflections,
            userPrefix: unlessExact(user.prefix),
            learnedCompletion: unlessExact(context.selectionHistory.completions(
                for: context.conversionReading,
                limit: 8
            )),
            symbolPrefix: unlessExact(symbols.prefix),
            systemPrefix: unlessExact(system.prefix),
            basicPrefix: unlessExact(basic.prefix),
            importedPrefix: unlessExact(imported.reading.prefix + imported.spelling.prefix),
            english: unlessExact(context.englishCandidates),
            japaneseEnglish: unlessExact(context.japaneseEnglishCandidates),
            uppercase: unlessExact(caseCandidates),
            recencyRanks: combinedDirectRanks,
            secondaryRanks: secondaryRanks,
            inflectionBaseRanks: context.learningEnabled
                ? context.selectionHistory.inflectionBaseRanks
                : [:],
            contextualCandidates: unlessExact(context.contextualCandidates),
            prioritizeKana: kana.first?.count == 1,
            longVowelNotationProtectedCandidates:
                longVowelNotationProtectedCandidates
        ))
    }

    /// The verb and adjective forms a conversion of the reading generates,
    /// such as 演っている for `yatteiru`, and the supplementary compositions
    /// of nouns, such as 便利になった, which tell a reconversion whether a
    /// reading restored for a text gives the text back
    public func generatedInflectionTexts(for reading: String) -> [String] {
        let (verbs, adjectives, supplementary, extended) = generatedInflections(
            for: reading,
            lookupReadings: RomajiCanonicalizer.dictionaryLookupInputs(
                from: reading
            )
        )
        return (verbs + adjectives + supplementary + extended).map(\.text)
            + particleCompositions(for: reading)
                .filter(\.isSupplementary).map(\.text)
    }

    private func generatedInflections(
        for reading: String,
        lookupReadings: [String]
    ) -> (
        verbs: [GeneratedInflectionCandidate],
        adjectives: [GeneratedInflectionCandidate],
        supplementary: [GeneratedInflectionCandidate],
        extended: [GeneratedInflectionCandidate]
    ) {
        let conjugations = verbConjugationGenerator.candidateGroups(
            for: reading
        )
        let adjectiveInflections = adjectiveInflectionGenerator
            .candidateGroups(for: reading)
        let inflections = Self.mergingGeneratedInflections(
            lookupReadings.flatMap { reading in
                verbInflectionGenerator.generatedCandidates(
                    for: reading,
                    conjugations: verbConjugations
                ) + VerbInflectionCandidateGenerator.generatedCandidates(
                    for: reading,
                    conjugations: verbConjugations,
                    lookup: systemEngine.candidates
                )
            }
        )
        let verbs = Self.mergingGeneratedInflections(
            conjugations.verbs + inflections
        )
        let adjectives = Self.mergingGeneratedInflections(
            adjectiveInflections.inflections + conjugations.adjectives
        )
        // A text generated already keeps its own base form
        let generated = Set((verbs + adjectives).map(\.text))
        let supplementary = Self.mergingGeneratedInflections(
            conjugations.supplementary + adjectiveInflections.supplementary
        ).filter { !generated.contains($0.text) }
        let generatedWithSupplementary = generated.union(
            supplementary.map(\.text)
        )
        return (
            verbs,
            adjectives,
            supplementary,
            Self.mergingGeneratedInflections(
                conjugations.extended + adjectiveInflections.extended
            ).filter { !generatedWithSupplementary.contains($0.text) }
        )
    }

    private static func mergingGeneratedInflections(
        _ candidates: [GeneratedInflectionCandidate]
    ) -> [GeneratedInflectionCandidate] {
        var order: [String] = []
        var basesByText: [String: Set<InflectionBaseIdentity>] = [:]
        for candidate in candidates {
            if basesByText[candidate.text] == nil {
                order.append(candidate.text)
            }
            basesByText[candidate.text, default: []].formUnion(candidate.bases)
        }
        return order.map { text in
            GeneratedInflectionCandidate(
                text: text,
                bases: (basesByText[text] ?? []).sorted {
                    $0.historyKey < $1.historyKey
                }
            )
        }
    }

    private func numericPrefixCandidates(
        for input: String,
        history: CandidateSelectionHistory,
        learningEnabled: Bool
    ) -> [String] {
        guard let parts = NumericPrefixCandidateComposer.parts(of: input) else {
            return []
        }
        let readings = RomajiCanonicalizer.dictionaryLookupInputs(
            from: parts.reading
        )
        let userReadings = RomajiCanonicalizer.legacyLongVowelLookupInputs(
            from: parts.reading
        )
        let user = mergedGroups(
            readings: userReadings,
            lookup: { userEngine.candidateGroups(matching: $0) }
        ).exact
        let system = mergedGroups(readings: readings) {
            systemEngine.candidateGroups(
                matching: $0,
                limit: maximumSystemPrefixCandidates
            )
        }.exact
        let basic = mergedGroups(
            readings: readings,
            lookup: { basicEngine.candidateGroups(matching: $0) }
        ).exact
        let kana = [
            romajiConverter.hiragana(from: parts.reading),
            romajiConverter.katakana(from: parts.reading)
        ].compactMap { $0 }
        let converted = CandidateRecencyOrderer.ordered(
            user + system + basic + kana,
            ranks: recencyRanks(
                for: parts.reading,
                history: history,
                learningEnabled: learningEnabled
            )
        )
        return NumericPrefixCandidateComposer.candidates(
            for: input,
            convertedReadings: converted
        )
    }

    private func particleCompositions(
        for input: String
    ) -> [ParticleComposition] {
        JapaneseParticleCandidateGenerator.compositions(
            for: input,
            adjectiveDictionary: adjectiveDictionary,
            verbConjugations: verbConjugations
        ) { reading in
            let readings = RomajiCanonicalizer.dictionaryLookupInputs(
                from: reading
            )
            let userReadings = RomajiCanonicalizer
                .legacyLongVowelLookupInputs(from: reading)
            return mergedCandidates(
                readings: userReadings,
                lookup: userEngine.candidates
            ) + mergedCandidates(
                readings: readings,
                lookup: basicEngine.candidates
            ) + mergedCandidates(
                readings: readings,
                lookup: systemEngine.candidates
            ) + importedGroups(readings: readings, spellings: []).reading.exact
        }
    }

    /// Splits imported matches by quality: `reading` matches the kana of
    /// the input, while `spelling` only matches the typed letters, such as
    /// SKK abbrev headwords that are English spellings
    private func importedGroups(
        readings: [String],
        spellings: [String]
    ) -> (reading: DictionaryCandidateGroups, spelling: DictionaryCandidateGroups) {
        var seenKana = Set<String>()
        let kanaReadings = readings.compactMap {
            romajiConverter.hiragana(from: $0)
        }.filter { seenKana.insert($0).inserted }
        let reading = mergedGroups(readings: kanaReadings) {
            importedEngine.candidateGroups(
                matching: $0,
                limit: maximumSystemPrefixCandidates
            )
        }
        guard !spellings.isEmpty else {
            return (reading, DictionaryCandidateGroups())
        }
        let readingMatches = Set(reading.exact + reading.prefix)
        let typed = mergedGroups(readings: spellings) {
            importedEngine.candidateGroups(
                matching: $0,
                limit: maximumSystemPrefixCandidates
            )
        }
        return (
            reading,
            DictionaryCandidateGroups(
                exact: typed.exact.filter { !readingMatches.contains($0) },
                prefix: typed.prefix.filter { !readingMatches.contains($0) }
            )
        )
    }

    private static func removingDuplicates(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private func recencyRanks(
        for reading: String,
        history: CandidateSelectionHistory,
        learningEnabled: Bool
    ) -> [String: Int] {
        guard learningEnabled else { return [:] }
        // A bracket follows the last choice of either side of its pair
        return history.ranksPairingBrackets(
            for: CandidateSelectionReading.historyReadings(for: reading),
            reading: reading
        )
    }

    private func mergedCandidates(
        readings: [String],
        lookup: (String) -> [String]
    ) -> [String] {
        var seen = Set<String>()
        return readings.flatMap(lookup).filter {
            seen.insert($0).inserted
        }
    }

    private func mergedGroups(
        readings: [String],
        lookup: (String) -> DictionaryCandidateGroups
    ) -> DictionaryCandidateGroups {
        var exact: [String] = []
        var prefix: [String] = []
        var exactSet = Set<String>()
        var prefixSet = Set<String>()
        for reading in readings {
            let groups = lookup(reading)
            for candidate in groups.exact
            where exactSet.insert(candidate).inserted {
                exact.append(candidate)
            }
            for candidate in groups.prefix
            where prefixSet.insert(candidate).inserted {
                prefix.append(candidate)
            }
        }
        prefix.removeAll { exactSet.contains($0) }
        return DictionaryCandidateGroups(exact: exact, prefix: prefix)
    }
}
