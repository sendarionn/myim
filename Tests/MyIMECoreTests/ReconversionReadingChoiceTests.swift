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
}
