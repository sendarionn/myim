import Testing
@testable import MyIMECore

@Suite
struct RomajiConverterTests {
    @Test
    func convertsExtendedSyllables() {
        let converter = RomajiConverter()

        #expect(converter.hiragana(from: "thi") == "てぃ")
        #expect(converter.katakana(from: "thi") == "ティ")
        #expect(converter.hiragana(from: "Tsuujou") == "つうじょう")
        #expect(converter.hiragana(from: "cha-to") == "ちゃーと")
        #expect(converter.hiragana(from: "matcha") == "まっちゃ")
        #expect(converter.hiragana(from: "sajesuto") == "さじぇすと")
        #expect(converter.katakana(from: "sajesuto") == "サジェスト")
        #expect(converter.katakana(from: "shefu") == "シェフ")
        #expect(converter.katakana(from: "che-n") == "チェーン")
        #expect(converter.katakana(from: "kwa-tetto") == "クァーテット")
        #expect(converter.katakana(from: "twuin") == "トゥイン")
    }

    @Test(arguments: [
        ("kyu-", "きゅー"), ("shu-", "しゅー"),
        ("chu-", "ちゅー"), ("nyu-", "にゅー"),
        ("hyu-", "ひゅー"), ("myu-", "みゅー"),
        ("ryu-", "りゅー"), ("gyu-", "ぎゅー"),
        ("byu-", "びゅー"), ("pyu-", "ぴゅー")
    ])
    func convertsContractedSoundsWithTypedLongVowels(
        input: String,
        expected: String
    ) {
        #expect(RomajiConverter().hiragana(from: input) == expected)
    }

    @Test
    func createsJapaneseSymbolCandidates() {
        #expect(
            JapaneseSymbolConverter.candidates(for: ",") == ["、", "，"]
        )
        #expect(
            JapaneseSymbolConverter.candidates(for: "[")
                == ["「", "［", "『", "【"]
        )
        #expect(
            JapaneseSymbolConverter.candidates(for: "]")
                == ["」", "］", "』", "】"]
        )
        #expect(
            JapaneseSymbolConverter.candidates(for: "(")
                == ["（", "「", "『"]
        )
        #expect(
            JapaneseSymbolConverter.candidates(for: "-")
                == ["ー", "－", "―", "−", "—"]
        )
        #expect(
            JapaneseSymbolConverter.candidates(for: "=")
                == ["＝", "≒", "≠", "≈"]
        )
        #expect(
            JapaneseSymbolConverter.candidates(for: "/")
                == ["・", "･", "／", "÷"]
        )
        for input in ["z-", "z[", "z]", "z,", "z.", "z/"] {
            #expect(JapaneseSymbolConverter.candidates(for: input).isEmpty)
        }
        #expect(
            JapaneseSymbolConverter.candidates(for: "|") == ["｜"]
        )
        #expect(JapaneseSymbolConverter.candidates(for: "zl") == ["→"])
        #expect(JapaneseSymbolConverter.candidates(for: "zh") == ["←"])
        #expect(JapaneseSymbolConverter.candidates(for: "zk") == ["↑"])
        #expect(JapaneseSymbolConverter.candidates(for: "zj") == ["↓"])
        #expect(JapaneseSymbolConverter.candidates(for: "a").isEmpty)
    }

    @Test
    func rejectsIncompleteInput() {
        #expect(RomajiConverter().hiragana(from: "th") == nil)
    }

    @Test
    func keepsLongVowelHyphensDistinctForDictionarySearch() {
        #expect(
            RomajiCanonicalizer.canonicalInput(from: "cha-to")
                == "cha-to"
        )
        #expect(
            RomajiCanonicalizer.canonicalInput(from: "ko-hi-")
                == "ko-hi-"
        )
        #expect(
            RomajiCanonicalizer.canonicalInput(from: "tuujou")
                == "tsuujou"
        )
        #expect(
            RomajiCanonicalizer.canonicalInput(from: "hukumu")
                == "fukumu"
        )
        #expect(
            RomajiCanonicalizer.canonicalInput(from: "syuusei")
                == "shuusei"
        )
        #expect(
            RomajiCanonicalizer.canonicalInput(from: "shuusei")
                == "shuusei"
        )
        #expect(
            RomajiCanonicalizer.canonicalInput(from: "hiduke")
                == "hizuke"
        )
    }

    @Test
    func separatesHyphenAndRepeatedVowelCandidates() {
        let candidates = ["きい", "キイ", "奇異", "聞い", "キー"]
        #expect(
            LongVowelNotationCandidateFilter.candidates(candidates, for: "ki-")
                == ["キー"]
        )
        #expect(
            LongVowelNotationCandidateFilter.candidates(candidates, for: "kii")
                == ["きい", "キイ", "奇異", "聞い"]
        )
    }

    @Test
    func preservesExactDictionaryCandidateContainingLongVowels() {
        let candidate = "リモートロックジャパン"

        #expect(
            LongVowelNotationCandidateFilter.candidates(
                [candidate, "キー"],
                for: "rlj",
                preserving: [candidate]
            ) == [candidate]
        )
    }

    @Test
    func preservesExactSymbolCandidateForHyphenatedReading() {
        #expect(
            LongVowelNotationCandidateFilter.candidates(
                ["おーむ", "オーム", "Ω"],
                for: "o-mu",
                preserving: ["Ω"]
            ) == ["おーむ", "オーム", "Ω"]
        )
        #expect(
            LongVowelNotationCandidateFilter.candidates(
                ["にゅー", "ニュー", "ν"],
                for: "nyu-",
                preserving: ["ν"]
            ) == ["にゅー", "ニュー", "ν"]
        )
    }

    @Test
    func preservesLiteralInputCandidateContainingHyphen() {
        #expect(
            LongVowelNotationCandidateFilter.candidates(
                ["Wi-Fi", "ワイファイ"],
                for: "Wi-Fi",
                preserving: ["Wi-Fi"]
            ) == ["Wi-Fi"]
        )
    }

    @Test
    func preservesTypedLongVowelsForDictionaryLookup() {
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "re-beru")
                == ["re-beru"]
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "ki-")
                == ["ki-"]
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "n-")
                == ["n-"]
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "huru-re")
                == ["huru-re", "furu-re"]
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "byu-")
                == ["byu-"]
        )
        #expect(
            RomajiCanonicalizer
                .longVowelNotationPreservingLookupInputs(from: "byu-")
                == ["byu-"]
        )
        #expect(
            RomajiCanonicalizer
                .longVowelNotationPreservingLookupInputs(from: "byuu")
                .isEmpty
        )
    }

    @Test
    func retainsLegacyLongVowelInputsForUserDictionaryCompatibility() {
        #expect(
            RomajiCanonicalizer.legacyLongVowelLookupInputs(from: "ki-")
                == ["ki-", "kii"]
        )
        #expect(
            RomajiCanonicalizer.legacyLongVowelLookupInputs(from: "huru-re")
                == ["huru-re", "furu-re", "huruure", "furuure"]
        )
    }

    @Test
    func findsKatakanaDictionaryCandidateFromTypedLongVowel() {
        let engine = ConversionEngine(entries: [
            DictionaryEntry(reading: "re-beru", candidates: ["レーベル"]),
            DictionaryEntry(reading: "reberu", candidates: ["レベル"])
        ])
        let found = RomajiCanonicalizer.dictionaryLookupInputs(
            from: "re-beru"
        ).flatMap { engine.candidateGroups(matching: $0).exact }
        let ordered = CandidatePipeline().candidates(
            from: CandidatePipeline.Input(
                kana: ["れーべる", "レーベル"],
                direct: found,
                other: [],
                recencyRanks: [:],
                prioritizeKana: false
            )
        )

        #expect(
            LongVowelNotationCandidateFilter.candidates(
                ordered,
                for: "re-beru"
            ).first == "レーベル"
        )
    }

    @Test
    func findsKatakanaDictionaryCandidateAfterCanonicalizingLongVowelInput() {
        let engine = ConversionEngine(entries: [
            DictionaryEntry(reading: "furu-re", candidates: ["フルーレ"])
        ])
        let found = RomajiCanonicalizer.dictionaryLookupInputs(
            from: "huru-re"
        ).flatMap { engine.candidateGroups(matching: $0).exact }
        let ordered = CandidatePipeline().candidates(
            from: CandidatePipeline.Input(
                kana: ["ふるーれ", "フルーレ"],
                direct: found,
                other: [],
                recencyRanks: [:],
                prioritizeKana: false
            )
        )

        #expect(
            LongVowelNotationCandidateFilter.candidates(
                ordered,
                for: "huru-re"
            ).first == "フルーレ"
        )
    }

    @Test
    func addsMoraicNVariantBeforeYForDictionarySearch() {
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "kinyou")
                .contains("kin'you")
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "nyuugaku")
                == ["nyuugaku"]
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(from: "konnyaku")
                == ["konnyaku"]
        )
    }

    @Test
    func canonicalizesOnlyCompleteJapaneseRomajiInput() {
        #expect(RomajiCanonicalizer.canonicalInput(from: "siru") == "shiru")
        #expect(RomajiCanonicalizer.canonicalInput(from: "syuusei") == "shuusei")
        #expect(RomajiCanonicalizer.canonicalInput(from: "rlj") == "rlj")
        #expect(RomajiCanonicalizer.canonicalInput(from: "chatgpt") == "chatgpt")
    }

    @Test
    func normalizedReadingsFindDictionaryCandidates() {
        let engine = ConversionEngine(entries: [
            DictionaryEntry(reading: "tsuujou", candidates: ["通常"]),
            DictionaryEntry(reading: "fukumu", candidates: ["含む"]),
            DictionaryEntry(reading: "shuusei", candidates: ["修正"]),
            DictionaryEntry(reading: "hizuke", candidates: ["日付"])
        ])

        #expect(
            engine.candidates(
                for: RomajiCanonicalizer.canonicalInput(
                    from: "tuujou"
                )
            ) == ["通常"]
        )
        #expect(
            engine.candidates(
                for: RomajiCanonicalizer.canonicalInput(
                    from: "hukumu"
                )
            ) == ["含む"]
        )
        #expect(
            engine.candidates(
                for: RomajiCanonicalizer.canonicalInput(
                    from: "syuusei"
                )
            ) == ["修正"]
        )
        #expect(engine.candidates(for: "hiduke") == ["日付"])
        #expect(
            engine.candidates(
                for: RomajiCanonicalizer.canonicalInput(
                    from: "shuusei"
                )
            ) == ["修正"]
        )
    }

    @Test
    func keepsVoicedAndUnvoicedInitialReadingsSeparate() {
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(
                from: "doori"
            ) == ["doori"]
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(
                from: "gawa"
            ) == ["gawa"]
        )
        #expect(
            RomajiCanonicalizer.dictionaryLookupInputs(
                from: "zumi"
            ) == ["zumi"]
        )
    }

    @Test
    func voicedLookupDoesNotFindUnvoicedDictionaryCandidate() {
        let engine = ConversionEngine(entries: [
            DictionaryEntry(reading: "doori", candidates: ["どおり"]),
            DictionaryEntry(reading: "toori", candidates: ["通り"])
        ])
        let candidates =
            RomajiCanonicalizer.dictionaryLookupInputs(
                from: "doori"
            )
            .flatMap {
                engine.candidates(for: $0)
            }

        #expect(candidates == ["どおり"])
    }
}
