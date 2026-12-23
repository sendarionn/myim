import Foundation

public struct CandidateSelectionHistory: Equatable, Codable, Sendable {
    public static let defaultMaximumEntryCount = 10_000
    public static let maximumReadingCount = 10_000
    public static let maximumCandidatesPerReading = 16

    public struct Stat: Equatable, Codable, Sendable {
        public var count: Int
        public var lastUsed: Int
    }

    public private(set) var ranks: [String: Int]
    private var statsByReading: [String: [String: Stat]]
    private var ranksByInflectionBase: [String: Int]
    private var maximumEntryCount: Int?
    private var nextRank: Int

    public init(
        ranks: [String: Int] = [:],
        maximumEntryCount: Int? = defaultMaximumEntryCount
    ) {
        self.maximumEntryCount = maximumEntryCount.map { max(1, $0) }
        let recentRanks = Self.compacted(
            ranks,
            limit: self.maximumEntryCount
        )
        self.ranks = recentRanks
        statsByReading = [:]
        ranksByInflectionBase = [:]
        self.nextRank = (recentRanks.values.max() ?? 0) + 1
    }

    public mutating func record(
        _ candidate: String,
        reading: String? = nil,
        inflectionBase: InflectionBaseIdentity? = nil
    ) {
        record(
            candidate,
            readings: reading.map { [$0] } ?? [],
            inflectionBase: inflectionBase
        )
    }

    public mutating func record(
        _ candidate: String,
        readings: [String],
        inflectionBase: InflectionBaseIdentity? = nil
    ) {
        guard !candidate.isEmpty else {
            return
        }
        ranks[candidate] = nextRank
        let normalizedReadings = Set(readings.lazy.map { $0.lowercased() })
            .filter { !$0.isEmpty }
        for reading in normalizedReadings {
            var readingStats = statsByReading[reading] ?? [:]
            var stat = readingStats[candidate]
                ?? Stat(count: 0, lastUsed: nextRank)
            stat.count = min(stat.count + 1, Int.max - 1)
            stat.lastUsed = nextRank
            readingStats[candidate] = stat
            readingStats = Self.compactedStats(
                readingStats,
                limit: Self.maximumCandidatesPerReading
            )
            statsByReading[reading] = readingStats
        }
        if let inflectionBase {
            ranksByInflectionBase[inflectionBase.historyKey] = nextRank
        }
        nextRank += 1
        if let maximumEntryCount, ranks.count > maximumEntryCount {
            ranks = Self.compacted(ranks, limit: maximumEntryCount)
        }
        compactReadingsIfNeeded()
        compactInflectionBasesIfNeeded()
    }

    public func rank(for inflectionBase: InflectionBaseIdentity) -> Int? {
        ranksByInflectionBase[inflectionBase.historyKey]
    }

    public var inflectionBaseRanks: [String: Int] {
        ranksByInflectionBase
    }

    public mutating func preserveRank(_ rank: Int, for candidate: String) {
        guard !candidate.isEmpty, rank > 0 else { return }
        ranks[candidate] = max(ranks[candidate] ?? 0, rank)
        nextRank = max(nextRank, rank + 1)
        if let maximumEntryCount, ranks.count > maximumEntryCount {
            ranks = Self.compacted(ranks, limit: maximumEntryCount)
        }
    }

    public mutating func remove(
        _ candidates: Set<String>,
        inflectionBases: Set<InflectionBaseIdentity> = []
    ) {
        guard !candidates.isEmpty || !inflectionBases.isEmpty else { return }
        for candidate in candidates {
            ranks.removeValue(forKey: candidate)
        }
        for base in inflectionBases {
            ranksByInflectionBase.removeValue(forKey: base.historyKey)
        }
        for reading in Array(statsByReading.keys) {
            var stats = statsByReading[reading] ?? [:]
            for candidate in candidates {
                stats.removeValue(forKey: candidate)
            }
            if stats.isEmpty {
                statsByReading.removeValue(forKey: reading)
            } else {
                statsByReading[reading] = stats
            }
        }
    }

    /// Readings that have candidates recorded under them
    public var recordedReadings: Set<String> {
        Set(statsByReading.keys)
    }

    public func recordedCandidates(for reading: String) -> Set<String> {
        guard let stats = statsByReading[reading.lowercased()] else { return [] }
        return Set(stats.keys)
    }

    @discardableResult
    public mutating func remove(
        _ candidates: Set<String>,
        forReading reading: String
    ) -> Int {
        guard !candidates.isEmpty else { return 0 }
        let normalizedReading = reading.lowercased()
        guard var stats = statsByReading[normalizedReading] else { return 0 }
        let previousCount = stats.count
        for candidate in candidates {
            stats.removeValue(forKey: candidate)
        }
        let removedCount = previousCount - stats.count
        guard removedCount > 0 else { return 0 }
        if stats.isEmpty {
            statsByReading.removeValue(forKey: normalizedReading)
        } else {
            statsByReading[normalizedReading] = stats
        }
        for candidate in candidates where !statsByReading.values.contains(
            where: { $0[candidate] != nil }
        ) {
            ranks.removeValue(forKey: candidate)
        }
        return removedCount
    }

    public func ranks(for reading: String) -> [String: Int] {
        ranks(for: [reading])
    }

    /// Every commit ranks the candidates already offered, from the first;
    /// see `candidates(for:)` for what is offered from the history itself
    public func ranks(for readings: [String]) -> [String: Int] {
        Self.renumbered(recordedStats(for: readings))
    }

    private static func renumbered(
        _ combinedStats: [String: Stat]
    ) -> [String: Int] {
        guard !combinedStats.isEmpty else {
            return [:]
        }
        let ordered = combinedStats.sorted {
            if $0.value.lastUsed != $1.value.lastUsed {
                return $0.value.lastUsed > $1.value.lastUsed
            }
            return $0.key < $1.key
        }
        return Dictionary(uniqueKeysWithValues: ordered.enumerated().map {
            ($0.element.key, ordered.count - $0.offset)
        })
    }

    /// Returns the original selection sequence values without renumbering
    /// them per reading, so ordinary candidates and stable preference IDs
    /// can be compared on the same recency scale
    public func lastUsedRanks(for readings: [String]) -> [String: Int] {
        recordedStats(for: readings).mapValues(\.lastUsed)
    }

    /// What the readings learned, on the sequence all choices share, with
    /// each bracket ranked by the last choice of either side of its pair
    public func ranksPairingBrackets(
        for readings: [String],
        reading: String
    ) -> [String: Int] {
        let readingRanks = lastUsedRanks(for: readings)
        return readingRanks.merging(
            BracketPairRanking.ranks(
                globalRanks: ranks,
                readingRanks: readingRanks,
                reading: reading
            ),
            uniquingKeysWith: max
        )
    }

    /// Candidates offered from the history alone, once established
    public func candidates(for readings: [String]) -> [String] {
        Self.renumbered(
            recordedStats(for: readings).filter {
                Self.isEstablished($0.key, count: $0.value.count)
            }
        ).sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key < $1.key
        }.map(\.key)
    }

    /// `including` picks the candidates before `limit` applies, so others
    /// do not crowd them out
    public func completions(
        for readingPrefix: String,
        limit: Int = 14,
        including: (String) -> Bool = { _ in true }
    ) -> [String] {
        let prefix = readingPrefix.lowercased()
        guard !prefix.isEmpty, limit > 0 else { return [] }
        var bestScores: [String: Double] = [:]
        for (reading, candidates) in statsByReading
        where reading != prefix && reading.hasPrefix(prefix) {
            let remainingLength = reading.count - prefix.count
            for (candidate, stat) in candidates
            where Self.isEstablished(candidate, count: stat.count)
                && including(candidate) {
                let age = max(nextRank - stat.lastUsed, 1)
                let score = log1p(Double(stat.count)) * 4
                    + 2 / log2(Double(age) + 2)
                    - Double(remainingLength) * 0.6
                bestScores[candidate] = max(bestScores[candidate] ?? -.infinity, score)
            }
        }
        return bestScores.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key < $1.key
        }.prefix(limit).map(\.key)
    }

    /// Alphanumerics and kana alone are also typed as they are, so one
    /// commit does not show the intent to reuse them; like their
    /// dictionary registration, they are offered from the history and
    /// completed from the second commit, though ranked from the first
    private static func isEstablished(_ candidate: String, count: Int) -> Bool {
        count >= 2
            || !UnselectedInputLearningPolicy.requiresRepeatedConfirmation(
                candidate
            )
    }

    private func recordedStats(
        for readings: [String]
    ) -> [String: Stat] {
        var combinedStats: [String: Stat] = [:]
        for reading in Set(readings.lazy.map { $0.lowercased() }) {
            for (candidate, stat) in statsByReading[reading] ?? [:] {
                if let existing = combinedStats[candidate] {
                    combinedStats[candidate] = Stat(
                        count: max(existing.count, stat.count),
                        lastUsed: max(existing.lastUsed, stat.lastUsed)
                    )
                } else {
                    combinedStats[candidate] = stat
                }
            }
        }
        return combinedStats
    }

    private static func compacted(
        _ ranks: [String: Int],
        limit: Int?
    ) -> [String: Int] {
        guard let limit, ranks.count > limit else { return ranks }
        let recent = ranks.sorted {
            $0.value == $1.value
                ? $0.key < $1.key
                : $0.value > $1.value
        }.prefix(limit)
        // Readings, inflection bases and dynamic formats share this sequence.
        return Dictionary(uniqueKeysWithValues: recent.map {
            ($0.key, $0.value)
        })
    }

    private static func compactedStats(
        _ stats: [String: Stat],
        limit: Int
    ) -> [String: Stat] {
        guard stats.count > limit else { return stats }
        guard let mostRecent = stats.max(by: {
            $0.value.lastUsed < $1.value.lastUsed
        }) else { return [:] }
        let retained = [mostRecent] + stats
            .filter { $0.key != mostRecent.key }
            .sorted {
                if $0.value.count != $1.value.count {
                    return $0.value.count > $1.value.count
                }
                if $0.value.lastUsed != $1.value.lastUsed {
                    return $0.value.lastUsed > $1.value.lastUsed
                }
                return $0.key < $1.key
            }
            .prefix(max(0, limit - 1))
        return Dictionary(uniqueKeysWithValues: retained.map {
            ($0.key, $0.value)
        })
    }

    private mutating func compactReadingsIfNeeded() {
        guard statsByReading.count > Self.maximumReadingCount else { return }
        let retained = statsByReading.sorted {
            let lhsLastUsed = $0.value.values.map(\.lastUsed).max() ?? 0
            let rhsLastUsed = $1.value.values.map(\.lastUsed).max() ?? 0
            if lhsLastUsed != rhsLastUsed {
                return lhsLastUsed > rhsLastUsed
            }
            return $0.key < $1.key
        }.prefix(Self.maximumReadingCount)
        statsByReading = Dictionary(uniqueKeysWithValues: retained.map {
            ($0.key, $0.value)
        })
    }

    private mutating func compactInflectionBasesIfNeeded() {
        guard let maximumEntryCount,
              ranksByInflectionBase.count > maximumEntryCount else { return }
        ranksByInflectionBase = Self.compacted(
            ranksByInflectionBase,
            limit: maximumEntryCount
        )
    }

    private enum CodingKeys: String, CodingKey {
        case ranks
        case statsByReading
        case ranksByInflectionBase
        case maximumEntryCount
        case nextRank
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        maximumEntryCount = try container.decodeIfPresent(
            Int.self,
            forKey: .maximumEntryCount
        ) ?? Self.defaultMaximumEntryCount
        maximumEntryCount = maximumEntryCount.map { max(1, $0) }
        ranks = Self.compacted(
            try container.decodeIfPresent(
                [String: Int].self,
                forKey: .ranks
            ) ?? [:],
            limit: maximumEntryCount
        )
        statsByReading = try container.decodeIfPresent(
            [String: [String: Stat]].self,
            forKey: .statsByReading
        ) ?? [:]
        ranksByInflectionBase = try container.decodeIfPresent(
            [String: Int].self,
            forKey: .ranksByInflectionBase
        ) ?? [:]
        for reading in Array(statsByReading.keys) {
            statsByReading[reading] = Self.compactedStats(
                statsByReading[reading] ?? [:],
                limit: Self.maximumCandidatesPerReading
            )
        }
        let latestReadingRank = statsByReading.values.lazy
            .flatMap { $0.values }.map(\.lastUsed).max() ?? 0
        nextRank = max(
            try container.decodeIfPresent(Int.self, forKey: .nextRank) ?? 1,
            max(ranks.values.max() ?? 0, latestReadingRank, ranksByInflectionBase.values.max() ?? 0) + 1
        )
        compactReadingsIfNeeded()
        compactInflectionBasesIfNeeded()
    }
}
