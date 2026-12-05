import Testing
@testable import MyIMECore

/// English completions in SKK mode come from the keys as typed and follow
/// the SKK candidates, without the okurigana narrowing them. The
/// completions here are given, not asked of the system's dictionary
@Suite
struct SKKEnglishCompletionTests {
    private func composition(_ keys: String) -> SKKComposition {
        var composition = SKKComposition(firstLetter: keys.first!)
        for key in keys.dropFirst() { composition.type(key) }
        return composition
    }

    /// What the input method does: the SKK candidates, then the completions
    /// of the keys as typed with their capitals restored
    private func offered(
        _ keys: String,
        standard: [Candidate] = [],
        okuriAri: [String] = [],
        completions: [String],
        ranks: [String: Int] = [:]
    ) -> [String] {
        let composition = composition(keys)
        let skk = SKKCandidateComposer.candidates(
            input: composition.romaji,
            composition: composition,
            standard: standard,
            okuriAri: { _ in okuriAri }
        )
        let english = completions.map {
            EnglishCandidateCaseRestorer.restore(typedInput: composition.typed, in: $0)
        }
        return SKKCandidateComposer.appendingEnglish(
            english, to: skk, reading: composition.romaji, recencyRanks: ranks
        ).map(\.storageText)
    }

    @Test
    func aCapitalisedWordGetsItsCompletionsWithTheCaseTyped() {
        #expect(offered("Ret", completions: ["return", "retina"]) == ["Return", "Retina"])
        #expect(offered("RET", completions: ["return"]) == ["RETurn"])
    }

    /// A capital inside the word marks okurigana for SKK, which narrows the
    /// Japanese candidates only
    @Test
    func capitalsInsideAWordDoNotRemoveItsCompletions() {
        // iCal starts in lower case, so it is no SKK conversion; its
        // completions keep the capital inside as typed
        #expect(EnglishCandidateCaseRestorer.restore(typedInput: "iCal", in: "ical") == "iCal")
        #expect(EnglishCandidateCaseRestorer.restore(typedInput: "iCal", in: "icalendar")
            == "iCalendar")
        #expect(offered("OpenAI", completions: ["openai"]) == ["OpenAI"])
    }

    @Test
    func skkCandidatesComeFirstAndKeepTheirOrder() {
        let standard = [Candidate(storageText: "書く", source: .systemDictionary, reading: "kaku")]
        #expect(offered("KaKu", standard: standard, okuriAri: ["書", "描"],
                        completions: ["kaku"]) == ["書く", "描く", "KaKu"])
        // Without completions the SKK candidates are as before
        #expect(offered("KaKu", standard: standard, okuriAri: ["書", "描"],
                        completions: []) == ["書く", "描く"])
    }

    @Test
    func aCompletionAlreadyOfferedIsNotRepeatedAndOneChosenComesFirst() {
        let standard = [Candidate(storageText: "Return", source: .userDictionary, reading: "return")]
        #expect(offered("Ret", standard: standard, completions: ["return", "retina"])
            == ["Return", "Retina"])
        #expect(offered("Ret", completions: ["return", "retina"], ranks: ["Retina": 5])
            == ["Retina", "Return"])
    }
}
