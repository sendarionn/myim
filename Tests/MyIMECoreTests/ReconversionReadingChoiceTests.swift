import Testing
@testable import MyIMECore

@Suite
struct ReconversionReadingChoiceTests {
    @Test
    func noInputLeavesTheTextAlone() {
        #expect(ReconversionReadingChoice.start(readings: []) == .none)
    }

    @Test
    func oneInputIsConvertedAtOnce() {
        #expect(
            ReconversionReadingChoice.start(readings: ["aku", "aku"])
                == .reconvert("aku")
        )
    }

    @Test
    func severalInputsAreOfferedOnceInLookupOrder() throws {
        guard case let .choose(choice) = ReconversionReadingChoice.start(
            readings: ["aku", "hiraku", "aku", "hiraku"]
        ) else {
            Issue.record("expected a choice")
            return
        }
        #expect(choice.readings == ["aku", "hiraku"])
        #expect(choice.selectedReading == "aku")
    }

    /// Inputs that differ only in how they are spelled are separate
    /// registrations and both offered
    @Test
    func spellingsOfOneReadingStaySeparate() {
        guard case let .choose(choice) = ReconversionReadingChoice.start(
            readings: ["shita", "sita"]
        ) else {
            Issue.record("expected a choice")
            return
        }
        #expect(choice.readings == ["shita", "sita"])
    }

    @Test
    func selectionMovesRoundTheInputs() {
        guard case var .choose(choice) = ReconversionReadingChoice.start(
            readings: ["aku", "hiraku", "kai"]
        ) else {
            Issue.record("expected a choice")
            return
        }
        choice.move(by: -1)
        #expect(choice.selectedReading == "kai")
        choice.move(by: 1)
        choice.move(by: 1)
        #expect(choice.selectedReading == "hiraku")
        let outside = choice.select(3)
        let last = choice.select(2)
        #expect(!outside)
        #expect(last)
        #expect(choice.selectedReading == "kai")
    }

    /// Imported SKK dictionaries key words by kana, which reverse lookup
    /// returns as they are; the kana is offered as the romaji that reads
    /// as it, merged with the same input already found
    @Test
    func kanaReadingsAreOfferedAsTheirRomaji() {
        guard case let .choose(choice) = ReconversionReadingChoice.start(
            readings: ["aku", "あく", "hiraku", "ひらく"]
        ) else {
            Issue.record("expected a choice")
            return
        }
        #expect(choice.readings == ["aku", "hiraku"])
    }

    @Test
    func kanaOnlyReadingsAreRestoredInLookupOrder() {
        guard case let .choose(choice) = ReconversionReadingChoice.start(
            readings: ["ひらく", "あく"]
        ) else {
            Issue.record("expected a choice")
            return
        }
        #expect(choice.readings == ["hiraku", "aku"])
    }

    @Test
    func inputsThatMergeIntoOneAreConvertedAtOnce() {
        #expect(
            ReconversionReadingChoice.start(readings: ["ひらく", "hiraku"])
                == .reconvert("hiraku")
        )
    }

    /// A kana reading whose romaji differs from an input already found is
    /// a separate input, as two spellings registered apart are
    @Test
    func kanaDoesNotMergeWithAnotherSpelling() {
        guard case let .choose(choice) = ReconversionReadingChoice.start(
            readings: ["shita", "sita", "した"]
        ) else {
            Issue.record("expected a choice")
            return
        }
        #expect(choice.readings.contains("shita"))
        #expect(choice.readings.contains("sita"))
        #expect(choice.readings.count == 2)
        #expect(choice.readings.allSatisfy { $0.allSatisfy(\.isASCII) })
    }

    /// Moraic n, doubled consonants, contracted sounds and long vowels
    /// come back as romaji that myim reads as the same kana
    @Test(arguments: [
        ("しんや", "shin'ya"),
        ("かんい", "kan'i"),
        ("きって", "kitte"),
        ("まっちゃ", "matcha"),
        ("きょう", "kyou"),
        ("らーめん", "ra-men"),
        ("ほん", "hon")
    ])
    func specialMoraeReadBackAsTheSameKana(kana: String, romaji: String) {
        #expect(
            ReconversionReadingChoice.start(readings: [kana])
                == .reconvert(romaji)
        )
        #expect(RomajiConverter().hiragana(from: romaji) == kana)
    }

    /// A reading that does not come back as romaji is not shown as kana
    /// nor replaced by a romaji that reads otherwise
    @Test
    func readingsWithoutRomajiAreLeftOut() {
        #expect(
            ReconversionReadingChoice.start(readings: ["ひらk", "漢字"])
                == .none
        )
        #expect(
            ReconversionReadingChoice.start(readings: ["ひらk", "aku"])
                == .reconvert("aku")
        )
    }
}
