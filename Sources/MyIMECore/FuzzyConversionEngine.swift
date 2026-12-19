import Foundation

/// How a second panel candidate was found
public enum FuzzyCandidateOrigin: Equatable, Sendable {
    /// The input corrected to another reading, such as `ahite` to `shite`;
    /// committing it is not a request to register the word, and only the
    /// corrected reading is learned
    case typoCorrection
    /// An English word the spelling service corrected the input to, such
    /// as `receive` for `recieve`; learned and registered as a corrected
    /// typo is, and converted by F9 and F10 in place of the input
    case englishCorrection
    /// A phrase learned from units committed in a row, found without any
    /// correction
    case learnedCompound
}

public struct FuzzyConversionMatch: Equatable, Sendable {
    public let reading: String
    public let candidates: [String]
    public let distance: Int
    public let isLearnable: Bool
    public let sourceTokens: [String]
    public let sourceReadings: [String?]
    public let origin: FuzzyCandidateOrigin

    public init(
        reading: String,
        candidates: [String],
        distance: Int,
        isLearnable: Bool = true,
        sourceTokens: [String] = [],
        sourceReadings: [String?] = [],
        origin: FuzzyCandidateOrigin = .typoCorrection
    ) {
        self.reading = reading
        self.candidates = candidates
        self.distance = distance
        self.isLearnable = isLearnable
        self.sourceTokens = sourceTokens
        self.sourceReadings = sourceReadings
        self.origin = origin
    }
}

public struct FuzzyConversionEngine: Sendable {
    private struct IndexedEntry: Sendable {
        let reading: String
        let characters: [Character]
        let candidates: [String]
        let order: Int
    }

    private static let indexedMaximumDistance = 2
    private static let aggressiveMinimumInputLength = 7
    private static let aggressiveMinimumConsonantCount = 4
    private static let aggressiveCandidateLimit = 192
    private static let aggressiveMatchLimit = 12
    private static let dictionaryOrderWeight = 0.32
    private let indexedEntries: [IndexedEntry]
    private let deletionIndex: SymmetricDeleteIndex
    private let aggressiveEntries: [IndexedEntry]
    private let consonantIndex: RomajiConsonantIndex
    private let entriesByReading: [String: IndexedEntry]

    public init(entries: [DictionaryEntry]) {
        var merged: [String: [String]] = [:]
        var readingOrder: [String] = []
        for entry in entries {
            let reading = RomajiCanonicalizer.canonicalInput(
                from: entry.input
            )
            guard !reading.isEmpty else {
                continue
            }
            if merged[reading] == nil {
                merged[reading] = []
                readingOrder.append(reading)
            }
            for candidate in entry.candidates
            where merged[reading]?.contains(candidate) == false {
                merged[reading]?.append(candidate)
            }
        }

        var entries: [IndexedEntry] = []
        var canonicalEntries: [IndexedEntry] = []
        var indexedByReading: [String: IndexedEntry] = [:]
        for (order, reading) in readingOrder.enumerated() {
            let canonicalEntry = IndexedEntry(
                reading: reading,
                characters: Array(reading),
                candidates: merged[reading] ?? [],
                order: order
            )
            indexedByReading[reading] = canonicalEntry
            canonicalEntries.append(canonicalEntry)
            for searchReading in Self.fuzzyReadingVariants(from: reading) {
                entries.append(
                    IndexedEntry(
                        reading: reading,
                        characters: Array(searchReading),
                        candidates: merged[reading] ?? [],
                        order: order
                    )
                )
            }
        }
        indexedEntries = entries
        deletionIndex = SymmetricDeleteIndex(
            terms: entries.map { String($0.characters) },
            maximumDistance: Self.indexedMaximumDistance
        )
        aggressiveEntries = canonicalEntries
        consonantIndex = RomajiConsonantIndex(
            terms: canonicalEntries.map {
                Self.consonantSkeleton(in: $0.reading)
            }
        )
        entriesByReading = indexedByReading
    }

    public func matches(
        for input: String,
        maximumDistance: Int? = nil,
        limit: Int = 3
    ) -> [FuzzyConversionMatch] {
        let reading = RomajiCanonicalizer.canonicalInput(from: input)
        let sourceReadings = Self.fuzzyReadingVariants(from: reading)
        let source = Array(reading)
        let allowedDistance = maximumDistance
            ?? Self.defaultMaximumDistance(forLength: source.count)
        guard !source.isEmpty, allowedDistance >= 0, limit > 0 else {
            return []
        }
        var bestMatches: [
            String: (IndexedEntry, Int, Int, Double, Double)
        ] = [:]
        let directCorrections = RomajiKeyboardTypoGenerator.corrections(
            for: reading
        ) + Self.adjacentTranspositions(in: reading)
        for correctedReading in directCorrections {
            let canonicalCorrection = RomajiCanonicalizer.canonicalInput(
                from: correctedReading
            )
            guard let entry = entriesByReading[canonicalCorrection],
                  entry.reading != reading else {
                continue
            }
            let typoCost = min(
                RomajiTypoScorer.cost(from: reading, to: entry.reading),
                RomajiTypoScorer.cost(from: reading, to: correctedReading)
            )
            bestMatches[entry.reading] = (
                entry,
                1,
                Self.commonPrefixLength(source, entry.characters),
                typoCost + Self.dictionaryOrderPenalty(entry.order),
                typoCost
            )
        }
        for sourceReading in sourceReadings {
            let sourceCharacters = Array(sourceReading)
            let identifiers = deletionIndex.candidateIdentifiers(
                for: sourceReading,
                maximumDistance: allowedDistance
            )
            for identifier in identifiers {
                let entry = indexedEntries[identifier]
                guard entry.reading != reading,
                      let distance = Self.damerauLevenshteinDistance(
                          sourceCharacters,
                          entry.characters,
                          maximumDistance: allowedDistance
                      ) else {
                    continue
                }
                let prefixLength = Self.commonPrefixLength(
                    sourceCharacters,
                    entry.characters
                )
                let typoCost = RomajiTypoScorer.cost(
                    from: sourceReading,
                    to: String(entry.characters)
                )
                let rankingCost = typoCost
                    + Self.dictionaryOrderPenalty(entry.order)
                if let current = bestMatches[entry.reading],
                   current.3 < rankingCost
                    || current.3 == rankingCost && current.1 < distance
                    || current.3 == rankingCost && current.1 == distance
                        && current.2 >= prefixLength {
                    continue
                }
                bestMatches[entry.reading] = (
                    entry,
                    distance,
                    prefixLength,
                    rankingCost,
                    typoCost
                )
            }
        }

        if maximumDistance == nil {
            let ordinaryMaximumCost = Self.maximumTypoCost(
                forLength: source.count
            )
            let acceptedOrdinaryReadings: Set<String> = Set(
                bestMatches.compactMap { element -> String? in
                    guard element.value.4 <= ordinaryMaximumCost,
                          Self.hasKeyboardLayoutEvidenceIfNeeded(
                            from: reading,
                            toAnyVariantOf: element.value.0.reading
                          ) else {
                        return nil
                    }
                    return element.key
                }
            )
            if acceptedOrdinaryReadings.isEmpty {
                for match in aggressiveMatches(
                    for: reading
                ) {
                    bestMatches[match.0.reading] = match
                }
            }
        }

        var matches = bestMatches.values.filter {
            let maximumCost = $0.1 > Self.indexedMaximumDistance
                ? Self.maximumAggressiveTypoCost(forLength: source.count)
                : Self.maximumTypoCost(forLength: source.count)
            return $0.4 <= maximumCost
                && Self.hasKeyboardLayoutEvidenceIfNeeded(
                    from: reading,
                    toAnyVariantOf: $0.0.reading
                )
        }
        matches.sort {
            if $0.3 != $1.3 {
                return $0.3 < $1.3
            }
            if $0.1 != $1.1 {
                return $0.1 < $1.1
            }
            if $0.2 != $1.2 {
                return $0.2 > $1.2
            }
            return $0.0.order < $1.0.order
        }
        return matches.prefix(limit).map {
            FuzzyConversionMatch(
                reading: $0.0.reading,
                candidates: $0.0.candidates,
                distance: $0.1
            )
        }
    }

    public static func defaultMaximumDistance(forLength length: Int) -> Int {
        switch length {
        case ..<4:
            0
        case 4...6:
            1
        default:
            2
        }
    }

    private static func dictionaryOrderPenalty(_ order: Int) -> Double {
        log1p(Double(order + 1)) * dictionaryOrderWeight
    }

    private static func maximumTypoCost(forLength length: Int) -> Double {
        switch length {
        case ..<4:
            0.5
        case 4...6:
            1
        default:
            1.25
        }
    }

    private func aggressiveMatches(
        for reading: String
    ) -> [(IndexedEntry, Int, Int, Double, Double)] {
        let source = Array(reading)
        let skeleton = Self.consonantSkeleton(in: reading)
        guard source.count >= Self.aggressiveMinimumInputLength,
              skeleton.count >= Self.aggressiveMinimumConsonantCount else {
            return []
        }
        let maximumCost = Self.maximumAggressiveTypoCost(
            forLength: source.count
        )
        let identifiers = consonantIndex.rankedCandidateIdentifiers(
            for: skeleton,
            minimumSharedNGramCount: 2,
            limit: Self.aggressiveCandidateLimit
        )
        var matches: [(IndexedEntry, Int, Int, Double, Double)] = []
        for identifier in identifiers {
            let entry = aggressiveEntries[identifier]
            guard entry.reading != reading else {
                continue
            }
            let scoredTargets = Self.fuzzyReadingVariants(
                from: entry.reading
            ).map({ target in
                (
                    target,
                    RomajiTypoScorer.aggressiveCost(
                        from: reading,
                        to: target
                    )
                )
            })
            guard let scoredTarget = scoredTargets.filter({
                Self.hasKeyboardLayoutEvidenceIfNeeded(
                    from: reading,
                    to: $0.0
                )
            }).min(by: { $0.1 < $1.1 }) else { continue }
            let target = scoredTarget.0
            let typoCost = scoredTarget.1
            guard typoCost <= maximumCost else { continue }
            let prefixLength = Self.commonPrefixLength(
                source,
                Array(target)
            )
            matches.append((
                entry,
                Self.indexedMaximumDistance + 1,
                prefixLength,
                typoCost + Self.dictionaryOrderPenalty(entry.order),
                typoCost
            ))
        }
        matches.sort {
            if $0.3 != $1.3 { return $0.3 < $1.3 }
            if $0.2 != $1.2 { return $0.2 > $1.2 }
            return $0.0.order < $1.0.order
        }
        return Array(matches.prefix(Self.aggressiveMatchLimit))
    }

    private static func maximumAggressiveTypoCost(forLength length: Int) -> Double {
        min(2.1, 1.35 + Double(max(0, length - 7)) * 0.1)
    }

    private static func consonantSkeleton(in reading: String) -> String {
        String(reading.filter {
            $0.isASCII && $0.isLetter && !"aeiou".contains($0)
        })
    }

    private static func hasKeyboardLayoutEvidenceIfNeeded(
        from source: String,
        to target: String
    ) -> Bool {
        let specialCharacters = source.filter {
            !$0.isLetter && $0 != "'" && $0 != "-"
        }
        guard !specialCharacters.isEmpty else { return true }
        if specialCharacters.allSatisfy({ target.contains($0) }) {
            return true
        }
        let hasDirectPhysicalNeighbor = specialCharacters.contains {
            sourceCharacter in
            target.contains { targetCharacter in
                guard targetCharacter.isLetter,
                      let distance = RomajiKeyboardGeometry.typoDistance(
                        from: sourceCharacter,
                        to: targetCharacter
                      ) else {
                    return false
                }
                return distance <= 1.25
            }
        }
        if hasDirectPhysicalNeighbor {
            return true
        }
        // `=` or `_` typed where the reading has the long-vowel mark
        if target.contains("-"), specialCharacters.allSatisfy({
            RomajiKeyboardGeometry.longVowelKeyNeighbors.contains($0)
        }) {
            return true
        }
        return RomajiTypoScorer.aggressiveCost(from: source, to: target)
            + 0.5
            < RomajiTypoScorer.cost(from: source, to: target)
    }

    private static func hasKeyboardLayoutEvidenceIfNeeded(
        from source: String,
        toAnyVariantOf target: String
    ) -> Bool {
        fuzzyReadingVariants(from: target).contains {
            hasKeyboardLayoutEvidenceIfNeeded(from: source, to: $0)
        }
    }

    private static func fuzzyReadingVariants(from reading: String) -> [String] {
        var variants: [String] = []
        var seen = Set<String>()
        func append(_ value: String) {
            guard !value.isEmpty, seen.insert(value).inserted else {
                return
            }
            variants.append(value)
        }

        let moraicN = collapsedMoraicN(in: reading)
        let apostrophe = reading.replacingOccurrences(of: "n'", with: "n")
        let nasal = normalizedLabialNasal(in: reading)
        let longVowels = normalizedLongVowels(in: reading)
        let expandedLongVowels = expandedLongVowels(in: reading)
        append(reading)
        append(moraicN)
        append(apostrophe)
        append(nasal)
        append(longVowels)
        append(expandedLongVowels)
        append(normalizedLongVowels(in: moraicN))
        append(normalizedLongVowels(in: apostrophe))
        append(normalizedLongVowels(in: nasal))
        append(normalizedLabialNasal(in: moraicN))
        return variants
    }

    private static func expandedLongVowels(in reading: String) -> String {
        var result = ""
        for character in reading {
            guard character == "-",
                  let previous = result.last,
                  "aeiou".contains(previous) else {
                result.append(character)
                continue
            }
            result.append(previous)
        }
        return result
    }

    private static func collapsedMoraicN(in reading: String) -> String {
        let characters = Array(reading)
        guard characters.count >= 2 else {
            return reading
        }
        var collapsed = ""
        var index = 0
        while index < characters.count {
            if characters[index] == "n",
               index + 1 < characters.count,
               characters[index + 1] == "n",
               index + 2 == characters.count
                || "aeiou".contains(characters[index + 2]) {
                collapsed.append("n")
                index += 2
                continue
            }
            collapsed.append(characters[index])
            index += 1
        }
        return collapsed
    }

    private static func normalizedLabialNasal(in reading: String) -> String {
        let characters = Array(reading)
        guard characters.count >= 2 else {
            return reading
        }
        var normalized = characters
        for index in 0..<(characters.count - 1)
        where characters[index] == "m"
            && "bmp".contains(characters[index + 1]) {
            normalized[index] = "n"
        }
        return String(normalized)
    }

    private static func normalizedLongVowels(in reading: String) -> String {
        let characters = Array(reading)
        guard characters.count >= 2 else {
            return reading
        }
        var normalized = ""
        var index = 0
        while index < characters.count {
            let current = characters[index]
            normalized.append(current)
            guard index + 1 < characters.count else {
                break
            }
            let next = characters[index + 1]
            let isLongVowel = current == next && "aeiou".contains(current)
                || current == "o" && next == "u"
                || current == "e" && next == "i"
            index += isLongVowel ? 2 : 1
        }
        return normalized
    }

    private static func commonPrefixLength(
        _ left: [Character],
        _ right: [Character]
    ) -> Int {
        zip(left, right).prefix { $0 == $1 }.count
    }

    private static func adjacentTranspositions(in input: String) -> [String] {
        let characters = Array(input)
        guard characters.count >= 2 else { return [] }
        return (0..<(characters.count - 1)).compactMap { index in
            guard characters[index] != characters[index + 1] else {
                return nil
            }
            var transposed = characters
            transposed.swapAt(index, index + 1)
            return String(transposed)
        }
    }

    private static func damerauLevenshteinDistance(
        _ source: [Character],
        _ target: [Character],
        maximumDistance: Int
    ) -> Int? {
        guard abs(source.count - target.count) <= maximumDistance else {
            return nil
        }
        if source.isEmpty {
            return target.count <= maximumDistance ? target.count : nil
        }
        if target.isEmpty {
            return source.count <= maximumDistance ? source.count : nil
        }

        var previousPrevious = [Int](repeating: 0, count: target.count + 1)
        var previous = Array(0...target.count)
        for sourceIndex in 1...source.count {
            var current = [Int](repeating: 0, count: target.count + 1)
            current[0] = sourceIndex
            var rowMinimum = current[0]
            for targetIndex in 1...target.count {
                let substitutionCost = source[sourceIndex - 1]
                    == target[targetIndex - 1] ? 0 : 1
                current[targetIndex] = min(
                    previous[targetIndex] + 1,
                    current[targetIndex - 1] + 1,
                    previous[targetIndex - 1] + substitutionCost
                )
                if sourceIndex > 1,
                   targetIndex > 1,
                   source[sourceIndex - 1] == target[targetIndex - 2],
                   source[sourceIndex - 2] == target[targetIndex - 1] {
                    current[targetIndex] = min(
                        current[targetIndex],
                        previousPrevious[targetIndex - 2] + 1
                    )
                }
                rowMinimum = min(rowMinimum, current[targetIndex])
            }
            if rowMinimum > maximumDistance {
                return nil
            }
            previousPrevious = previous
            previous = current
        }
        return previous[target.count] <= maximumDistance
            ? previous[target.count]
            : nil
    }
}
