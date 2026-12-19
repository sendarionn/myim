import Foundation
import Testing
@testable import MyIMECore

@Suite
struct EnglishTypoCorrectionTests {
    @Test(arguments: [
        ("teh", "the"),
        ("recieve", "receive"),
        ("helllo", "hello"),
        ("enviroment", "environment"),
        ("gello", "hello"),
        ("imformation", "information"),
        ("wierd", "weird")
    ])
    func correctsCommonSlipsWithinOneEdit(typed: String, word: String) {
        #expect(EnglishTypoCorrection.score(Array(typed), Array(word)).distance == 1)
        let matches = EnglishTypoCorrection.matches(
            typedInput: typed,
            guesses: [word],
            excluding: []
        )
        #expect(matches.map(\.candidates) == [[word]])
        #expect(matches.first?.reading == word)
        #expect(matches.first?.origin == .typoCorrection)
    }

    @Test
    func ordersByDistanceThenByTheLikelierSlip() {
        // `g` is beside `h`, `j` is not beside `y`
        let matches = EnglishTypoCorrection.matches(
            typedInput: "gello",
            guesses: ["yellow", "jello", "hello", "cello"],
            excluding: []
        )
        #expect(matches.map { $0.candidates[0] }.prefix(2) == ["hello", "jello"])
        #expect(matches.last?.candidates == ["yellow"])
    }

    /// The guesses macOS returned for these inputs when this was written
    @Test
    func swappedLettersComeBeforeANeighbouringKey() {
        #expect(EnglishTypoCorrection.matches(
            typedInput: "teh",
            guesses: ["the", "tbh", "ten", "tea", "feh", "yeh", "ted", "tee"],
            excluding: []
        ).first?.candidates == ["the"])
        #expect(EnglishTypoCorrection.matches(
            typedInput: "helllo",
            guesses: ["hello", "he'll"],
            excluding: []
        ).map(\.candidates) == [["hello"]])
    }

    @Test
    func shortInputsAreNotCorrectedFar() {
        #expect(EnglishTypoCorrection.matches(
            typedInput: "teh",
            guesses: ["tech", "eh", "tease"],
            excluding: []
        ).map { $0.candidates[0] } == ["tech", "eh"])
        #expect(EnglishTypoCorrection.matches(
            typedInput: "te",
            guesses: ["the"],
            excluding: []
        ).isEmpty)
    }

    @Test
    func keepsTheTypedCase() {
        func corrected(_ typed: String, _ guess: String) -> String? {
            EnglishTypoCorrection.matches(
                typedInput: typed,
                guesses: [guess],
                excluding: []
            ).first?.candidates.first
        }
        #expect(corrected("Recieve", "receive") == "Receive")
        #expect(corrected("RECIEVE", "receive") == "RECEIVE")
        #expect(corrected("ReCieve", "receive") == "receive")
        #expect(corrected("englsh", "English") == "English")
    }

    @Test
    func skipsDuplicatesPhrasesAndTheTypedWord() {
        let matches = EnglishTypoCorrection.matches(
            typedInput: "recieve",
            guesses: ["receive", "Receive", "re ceive", "recieve", "relieve"],
            excluding: ["relieve"]
        )
        #expect(matches.map { $0.candidates[0] } == ["receive"])
    }

    @Test
    func englishCorrectionsJoinTheTierOfTheirDistance() async {
        let source = FuzzyCandidateSource(
            query: "recieve",
            visibleCandidates: [],
            userDictionary: LayeredConversionEngine(engines: []),
            basicDictionary: ConversionEngine(entries: []),
            mozcDictionary: IndexedDictionaryEngine(),
            fuzzyRepository: FuzzyEngineRepository()
        )
        let tiers = await source.matchTiers(englishCorrections: [
            FuzzyConversionMatch(reading: "receive", candidates: ["receive"], distance: 1),
            FuzzyConversionMatch(reading: "relieved", candidates: ["relieved"], distance: 2)
        ])
        #expect(tiers.count == 4)
        #expect(tiers[1].map(\.reading) == ["receive"])
        #expect(tiers[2].map(\.reading) == ["relieved"])

        var session = FuzzyCandidateSession()
        session.replace(matchTiers: tiers, recencyRanks: [:])
        #expect(session.candidates.map(\.storageText) == ["receive", "relieved"])
        #expect(session.candidates.first?.userDictionaryEntry == nil)
        #expect(FuzzySelectionLearning.historyReadings(
            for: session.candidates[0],
            query: "recieve"
        ).contains("receive"))
        #expect(!FuzzySelectionLearning.historyReadings(
            for: session.candidates[0],
            query: "recieve"
        ).contains("recieve"))
    }
}
