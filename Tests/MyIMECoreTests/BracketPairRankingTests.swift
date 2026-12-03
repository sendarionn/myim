import Foundation
import Testing
@testable import MyIMECore

/// Choosing one side of a bracket pair ranks the other side with it, in
/// the order of the candidates already offered
@Suite
struct BracketPairRankingTests {
    private let special = SpecialConversionCandidateSource()

    /// The brackets offered for a key typed alone, ordered as the input
    /// method orders them
    private func brackets(_ key: String, _ history: CandidateSelectionHistory) -> [String] {
        let result = special.result(for: .init(input: key))!
        return result.orderedCandidates(recencyRanks: history.ranksPairingBrackets(
            for: CandidateSelectionReading.historyReadings(for: key),
            reading: key
        )).map(\.storageText)
    }

    @Test
    func pairsCoverEveryBracketOnceWithItsOwnWidth() {
        for pair in SelectionBracketPair.all {
            #expect(SelectionBracketPair.partner(of: pair.opening) == pair.closing)
            #expect(SelectionBracketPair.partner(of: pair.closing) == pair.opening)
        }
        #expect(SelectionBracketPair.partner(of: "（") == "）")
        #expect(SelectionBracketPair.partner(of: "(") == ")")
        #expect(SelectionBracketPair.partner(of: "括") == nil)
    }

    @Test
    func anOpeningBracketChosenRanksItsClosingBracket() {
        var history = CandidateSelectionHistory()
        #expect(brackets("]", history) == ["」", "］", "』", "】"])
        history.record("【", reading: "[")
        // The defined first stays first, as it does for any symbol key
        #expect(brackets("]", history) == ["」", "】", "］", "』"])
    }

    @Test
    func aClosingBracketChosenRanksItsOpeningBracket() {
        var history = CandidateSelectionHistory()
        history.record("』", reading: "]")
        #expect(brackets("[", history) == ["「", "『", "［", "【"])
    }

    /// The pair chosen last comes first, whichever side it was chosen on
    @Test
    func thePairChosenLastComesFirst() {
        var history = CandidateSelectionHistory()
        history.record("【", reading: "[")
        history.record("』", reading: "]")
        #expect(brackets("[", history) == ["「", "『", "【", "［"])
        history.record("】", reading: "]")
        #expect(brackets("[", history) == ["「", "【", "『", "［"])
        history.record("［", reading: "[")
        #expect(brackets("]", history) == ["」", "］", "】", "』"])
    }

    @Test
    func fullAndHalfWidthAreKeptApart() {
        var history = CandidateSelectionHistory()
        history.record("［", reading: "[")
        let ranks = history.ranksPairingBrackets(for: ["]"], reading: "]")
        #expect(ranks["］"] != nil)
        #expect(ranks["]"] == nil)
        #expect(ranks["）"] == nil)
    }

    @Test
    func theOrderSurvivesARestart() throws {
        var history = CandidateSelectionHistory()
        history.record("『", reading: "[")
        let restored = try JSONDecoder().decode(
            CandidateSelectionHistory.self,
            from: JSONEncoder().encode(history)
        )
        #expect(brackets("]", restored) == ["」", "』", "］", "】"])
    }

    // MARK: Ordinary conversion

    private let source = StandardConversionCandidateSource(
        userEngine: LayeredConversionEngine(engines: []),
        importedEngine: LayeredConversionEngine(engines: []),
        basicEngine: ConversionEngine(entries: [
            DictionaryEntry(reading: "kakko", candidates: ["括弧", "確固", "（", "）"])
        ]),
        symbolEngine: ConversionEngine(entries: []),
        systemEngine: IndexedDictionaryEngine(),
        verbInflectionGenerator: VerbInflectionCandidateGenerator(entries: [])
    )

    private func converted(_ input: String, _ history: CandidateSelectionHistory) -> [String] {
        source.candidates(for: .init(
            input: input,
            conversionReading: input,
            selectionHistory: history
        )).map(\.storageText)
    }

    /// A bracket chosen for its key neither adds brackets to a word's
    /// candidates nor moves them above the word
    @Test
    func bracketsChosenElsewhereDoNotChangeAWord() {
        let before = converted("kakko", CandidateSelectionHistory())
        var history = CandidateSelectionHistory()
        history.record("】", reading: "]")
        history.record("）", reading: ")")
        let after = converted("kakko", history)
        #expect(after == before)
        #expect(!after.contains("【"))
        #expect(!after.contains("】"))
    }

    /// Once a bracket was chosen for the word, its pair follows the choice
    @Test
    func aWordWithAChosenBracketRanksItsPair() {
        var history = CandidateSelectionHistory()
        history.record("（", reading: "kakko")
        let after = converted("kakko", history)
        #expect(Array(after.prefix(2)) == ["（", "）"])
        #expect(Set(after) == Set(converted("kakko", CandidateSelectionHistory())))
    }
}
