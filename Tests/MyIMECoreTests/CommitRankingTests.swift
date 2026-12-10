import Foundation
import Testing
@testable import MyIMECore

/// Each commit, with a candidate chosen or as typed, ranks the committed
/// text from the first time; offering it from the history alone still
/// takes the commits it took before
@Suite
struct CommitRankingTests {
    private let source = StandardConversionCandidateSource(
        userEngine: LayeredConversionEngine(engines: [
            ConversionEngine(entries: [
                DictionaryEntry(reading: "kyou", candidates: ["kyou"])
            ])
        ]),
        importedEngine: LayeredConversionEngine(engines: []),
        basicEngine: ConversionEngine(entries: [
            DictionaryEntry(reading: "kyou", candidates: ["今日", "橋", "饗"])
        ]),
        symbolEngine: ConversionEngine(entries: []),
        systemEngine: IndexedDictionaryEngine(),
        verbInflectionGenerator: VerbInflectionCandidateGenerator(entries: [])
    )

    private static let today = JavaScriptExtensionCandidate(
        value: "20261210",
        kind: .dynamicDateTime,
        preferenceID: "dynamic_date:kyou:YYYYMMDD"
    )

    private func candidates(
        _ input: String,
        _ history: CandidateSelectionHistory
    ) -> [String] {
        source.candidates(for: .init(
            input: input,
            conversionReading: input,
            javaScriptCandidates: [Self.today],
            selectionHistory: history
        )).map(\.storageText)
    }

    private static func commit(
        _ candidate: String,
        typed input: String,
        to history: inout CandidateSelectionHistory
    ) {
        history.record(
            candidate,
            readings: CandidateSelectionReading.historyReadings(for: input)
        )
    }

    @Test
    func registeredWordCommittedOnceComesFirst() {
        var history = CandidateSelectionHistory()
        Self.commit("饗", typed: "kyou", to: &history)
        Self.commit("橋", typed: "kyou", to: &history)
        history.record(Self.today.preferenceID!, readings: [])
        #expect(candidates("kyou", history).prefix(3) == ["20261210", "橋", "饗"])

        Self.commit("kyou", typed: "kyou", to: &history)
        #expect(candidates("kyou", history).first == "kyou")

        Self.commit("橋", typed: "kyou", to: &history)
        #expect(candidates("kyou", history).prefix(2) == ["橋", "kyou"])
    }

    @Test
    func kanaShownAlreadyRisesFromOneCommit() {
        var history = CandidateSelectionHistory()
        let before = candidates("kyou", history)
        #expect(before.contains("きょう"))
        #expect(before.first != "きょう")

        Self.commit("きょう", typed: "kyou", to: &history)

        #expect(candidates("kyou", history).first == "きょう")
    }

    /// Text not offered by any source is not added from one commit, nor
    /// completed from a partial reading
    @Test
    func unofferedTextNeedsTheSecondCommit() {
        var history = CandidateSelectionHistory()
        Self.commit("abc123", typed: "abc123", to: &history)

        #expect(history.candidates(for: ["abc123"]).isEmpty)
        #expect(!history.completions(for: "abc1").contains("abc123"))
        #expect(history.ranks(for: "abc123")["abc123"] != nil)

        Self.commit("abc123", typed: "abc123", to: &history)

        #expect(history.candidates(for: ["abc123"]) == ["abc123"])
        #expect(history.completions(for: "abc1").contains("abc123"))
    }
}
