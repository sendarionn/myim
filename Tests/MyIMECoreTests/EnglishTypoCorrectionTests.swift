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
        #expect(matches.first?.origin == .englishCorrection)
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
    func englishCorrectionsComeBeforeJapaneseOnes() async {
        let source = FuzzyCandidateSource(
            query: "kouhp",
            visibleCandidates: [],
            userDictionary: LayeredConversionEngine(engines: []),
            basicDictionary: ConversionEngine(entries: [
                DictionaryEntry(reading: "kouho", candidates: ["候補"])
            ]),
            mozcDictionary: IndexedDictionaryEngine(),
            fuzzyRepository: FuzzyEngineRepository(),
            learnedCompounds: [LearnedCompoundPrediction(
                text: "候補者",
                reading: "kouhosha",
                sourceTokens: ["候補", "者"],
                sourceReadings: ["kouho", "sha"]
            )]
        )
        let tiers = await source.matchTiers(englishCorrections: [
            FuzzyConversionMatch(reading: "kouho", candidates: ["Kouho"], distance: 1),
            FuzzyConversionMatch(reading: "koupe", candidates: ["Koupe"], distance: 2)
        ])
        var session = FuzzyCandidateSession()
        // History of the Japanese correction does not move it ahead
        session.replace(matchTiers: tiers, recencyRanks: ["候補": 10])
        #expect(session.candidates.map(\.storageText).prefix(4)
            == ["候補者", "Kouho", "Koupe", "候補"])
    }

    @Test
    func englishCorrectionIsLearnedOnlyAsItsCorrectedSpelling() async {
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
        var session = FuzzyCandidateSession()
        session.replace(matchTiers: tiers, recencyRanks: ["relieved": 5])
        #expect(session.candidates.map(\.storageText) == ["receive", "relieved"])
        #expect(session.candidates.first?.userDictionaryEntry == nil)
        let readings = FuzzySelectionLearning.historyReadings(
            for: session.candidates[0],
            query: "recieve"
        )
        #expect(readings.contains("receive"))
        #expect(!readings.contains("recieve"))
    }
}
