import Testing
@testable import MyIMECore

@Suite
struct InputFormConverterTests {
    @Test
    func convertsFunctionKeyForms() {
        #expect(InputFormConverter.convert("miru", to: .hiragana) == "みる")
        #expect(InputFormConverter.convert("miru", to: .fullWidthKatakana) == "ミル")
        #expect(InputFormConverter.convert("miru", to: .halfWidthKatakana) == "ﾐﾙ")
        #expect(InputFormConverter.convert("Miru12", to: .fullWidthAlphanumeric) == "Ｍｉｒｕ１２")
        #expect(InputFormConverter.convert("Miru12", to: .halfWidthAlphanumeric) == "Miru12")
        #expect(
            InputFormConverter.convert(
                "Miru１２-test",
                to: .halfWidthUppercaseAlphanumeric
            ) == "MIRU12-TEST"
        )
    }

    @Test(arguments: [
        (InputForm.hiragana, "2026ねん"),
        (.fullWidthKatakana, "2026ネン"),
        (.halfWidthKatakana, "2026ﾈﾝ"),
        (.fullWidthAlphanumeric, "２０２６ｎｅｎ"),
        (.halfWidthUppercaseAlphanumeric, "2026NEN")
    ])
    func convertsMixedNumberInput(form: InputForm, expected: String) {
        #expect(InputFormConverter.convert("2026nen", to: form) == expected)
    }

    @Test
    func kanaFormsKeepUnconvertedCharactersAndDigitWidths() {
        #expect(InputFormConverter.convert("2026nen#Q", to: .hiragana) == "2026ねん#Q")
        #expect(InputFormConverter.convert("２０２６nen!", to: .halfWidthKatakana) == "２０２６ﾈﾝ!")
        #expect(RomajiConverter().hiragana(from: "2026nen") == nil)
    }

    @Test
    func aFunctionKeySelectionCommitsOnlyItsConversionUnit() throws {
        let input = "2026nen#tsugi"
        let split = try #require(SequentialConversionSplit.split(input))
        let text = try #require(InputFormConverter.convert(split.unit, to: .hiragana))
        let candidate = Candidate(
            storageText: text, source: .specialConversion,
            attributes: [.replacesWholeConversionUnit]
        )
        #expect(CandidateSelectionProjection.markedText(
            for: candidate, conversionSuffix: "nen", suffix: split.remainder
        ) == "2026ねん#tsugi")
        #expect(SequentialConversionSplit.returnCommit(
            input: input, split: split,
            selectedValue: candidate.commitText(appendingConversionSuffix: "nen")
        ) == ("2026ねん", "#tsugi"))
        #expect(SystemCompositionCommitPlan.resolve(
            originalInput: input, selectedCandidate: candidate,
            conversionSuffix: "nen", compositionSuffix: split.remainder
        ).committedText == "2026ねん#tsugi")
    }
}
