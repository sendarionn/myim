import Foundation
import Testing
@testable import MyIMECore

@Suite
struct SKKCompositionTests {
    /// Keys as typed, a capital standing for one typed with Shift
    private func composition(_ keys: String) -> SKKComposition {
        var composition = SKKComposition(firstLetter: keys.first!)
        for key in keys.dropFirst() {
            composition.type(key)
        }
        return composition
    }

    @Test
    func theSecondCapitalStartsTheOkurigana() throws {
        let kaku = composition("KaKu")
        #expect(kaku.romaji == "kaku")
        #expect(kaku.parts == ("ka", "ku"))
        #expect(try #require(kaku.reading()) == .init(stem: "か", okurigana: "く", okuriAriKey: "かk"))
        let taberu = composition("TaBeru")
        #expect(taberu.parts == ("ta", "beru"))
        #expect(try #require(taberu.reading()).okuriAriKey == "たb")
        #expect(composition("Kanji").okuriganaStart == nil)
    }

    /// Capitals typed together at the start are the stem; the first capital
    /// after a lowercase letter starts the okurigana
    @Test
    func capitalsAtTheStartAreTheStem() throws {
        for keys in ["TorituKe", "TORituKe", "ToritsuKe", "TORitsuKe"] {
            let keys = composition(keys)
            #expect(try #require(keys.reading()).okuriAriKey == "とりつk")
            #expect(try #require(keys.reading()).okurigana == "け")
        }
        #expect(composition("TORituKe").typed == "TORituKe")
        #expect(composition("TAB").okuriganaStart == nil)
        #expect(composition("SKK").okuriganaStart == nil)
        #expect(composition("TaBeru").okuriganaStart == 2)
    }

    @Test
    func deletingIntoTheStemForgetsTheOkurigana() {
        var kaku = composition("KaKu")
        kaku.shorten(to: 3)
        #expect(kaku.okuriganaStart == 2)
        kaku.shorten(to: 2)
        #expect(kaku.okuriganaStart == nil)
        #expect(kaku.typed == "Ka")
    }

    /// Okurigana marked say what is meant: the okuri-ari entries come first
    /// in the dictionary's order, then the ordinary candidates that convert
    /// the stem and end in the okurigana; the reading as a whole is not
    /// offered
    @Test
    func okuriAriEntriesComeBeforeTheOrdinaryCandidates() {
        let kaku = composition("KaKu")
        let standard = ["角", "書く", "かく", "描く", "格"].map {
            Candidate(storageText: $0, source: .systemDictionary, reading: "kaku")
        }
        let candidates = SKKCandidateComposer.candidates(
            input: "kaku",
            composition: kaku,
            standard: standard,
            okuriAri: { $0 == "かk" ? ["書", "欠"] : [] }
        ).map(\.storageText)
        #expect(candidates == ["書く", "欠く", "描く"])
    }

    /// 取り付け ranked first by ordinary conversion or learning still
    /// follows the entries for とりつk, in their order either way
    @Test
    func theOkuriAriOrderWinsOverTheOrdinaryRanking() throws {
        let toritsuke = composition("ToritsuKe")
        #expect(try #require(toritsuke.reading()).okuriAriKey == "とりつk")
        let standard = ["取り付け", "取付け", "鳥付け", "取付"].map {
            Candidate(storageText: $0, source: .systemDictionary, reading: "toritsuke")
        }
        func candidates(_ entries: [String]) -> [String] {
            SKKCandidateComposer.candidates(
                input: "toritsuke",
                composition: toritsuke,
                standard: standard,
                okuriAri: { $0 == "とりつk" ? entries : [] }
            ).map(\.storageText)
        }
        #expect(candidates(["取付", "取り付"])
            == ["取付け", "取り付け", "鳥付け"])
        #expect(candidates(["取り付", "取付"])
            == ["取り付け", "取付け", "鳥付け"])
        // Without okurigana marked the ordinary order stays
        #expect(SKKCandidateComposer.candidates(
            input: "toritsuke",
            composition: composition("Toritsuke"),
            standard: standard,
            okuriAri: { _ in ["取付"] }
        ).map(\.storageText) == ["取り付け", "取付け", "鳥付け", "取付"])
    }

    /// Capitals alone mark no okurigana; with no word of the reading there
    /// is no candidate, and Return commits the keys as typed
    @Test
    func capitalsAloneKeepTheirCase() {
        let skk = composition("SKK")
        #expect(skk.typed == "SKK")
        #expect(skk.romaji == "skk")
        #expect(SKKCandidateComposer.candidates(
            input: "skk", composition: skk, standard: [], okuriAri: { _ in [] }
        ).isEmpty)
    }

    /// A word chosen before goes first, okuri-ari or not; the rest keep
    /// the dictionaries' order
    @Test
    func wordsChosenBeforeGoFirst() {
        let standard = ["書く", "描く"].map {
            Candidate(storageText: $0, source: .systemDictionary, reading: "kaku")
        }
        func candidates(_ ranks: [String: Int]) -> [String] {
            SKKCandidateComposer.candidates(
                input: "kaku",
                composition: composition("KaKu"),
                standard: standard,
                recencyRanks: ranks,
                okuriAri: { $0 == "かk" ? ["書", "欠"] : [] }
            ).map(\.storageText)
        }
        #expect(candidates([:]) == ["書く", "欠く", "描く"])
        #expect(candidates(["描く": 10]) == ["描く", "書く", "欠く"])
        #expect(candidates(["欠く": 3, "描く": 10]) == ["描く", "欠く", "書く"])
    }

    /// The reading in hiragana is no conversion; words mixing kana and kanji
    /// and katakana words stay
    @Test
    func theReadingInHiraganaIsNotOffered() {
        let standard = ["かんじ", "漢字", "カンジ", "感じ"].map {
            Candidate(storageText: $0, source: .systemDictionary, reading: "kanji")
        }
        #expect(SKKCandidateComposer.candidates(
            input: "kanji", composition: composition("Kanji"), standard: standard, okuriAri: { _ in [] }
        ).map(\.storageText) == ["漢字", "カンジ", "感じ"])
    }

    @Test
    func incompleteOkuriganaOfferNothingYet() {
        #expect(SKKCandidateComposer.candidates(
            input: "kak", composition: composition("KaK"), standard: [], okuriAri: { _ in ["書"] }
        ).isEmpty)
    }

    /// Without okurigana the words that read exactly as typed are offered,
    /// and nothing is added to them
    @Test
    func withoutOkuriganaTheOrdinaryCandidatesStay() {
        let standard = [Candidate(storageText: "スウィフト", source: .systemDictionary)]
        let candidates = SKKCandidateComposer.candidates(
            input: "swift", composition: composition("Swift"), standard: standard, okuriAri: { _ in [] }
        ).map(\.storageText)
        #expect(candidates == ["スウィフト"])
    }

    @Test
    func okuriAriEntriesAreKeptApart() {
        let result = SKKDictionaryParser().parse("""
        かk /書/描/
        かんじ /漢字/
        """)
        #expect(result.entries.map(\.reading) == ["かんじ"])
        #expect(result.okuriAriEntries == [DictionaryEntry(reading: "かk", candidates: ["書", "描"])])
    }

    /// The switch of earlier versions, off by default, no longer keeps the
    /// conversion away. Registered values stay in memory and out of the
    /// user's settings
    @Test
    func skkConversionIsAvailableWhateverTheFormerSetting() throws {
        UserDefaults.standard.register(defaults: ["SKKModeEnabled": false])
        let kaku = composition("KaKu")

        #expect(kaku.typed == "KaKu")
        #expect(try #require(kaku.reading()).okuriAriKey == "かk")
        #expect(SKKCandidateComposer.candidates(
            input: kaku.romaji,
            composition: kaku,
            standard: [],
            okuriAri: { $0 == "かk" ? ["書"] : [] }
        ).map(\.storageText) == ["書く"])
    }
}

@Suite
struct SKKExactReadingTests {
    /// An SKK conversion asks only for words that read exactly as typed: no
    /// completions, English or predictions come with them
    @Test
    func onlyWordsOfTheReadingAreOffered() {
        let system = IndexedDictionaryEngine(
            data: Data("kanji\t漢字\nkanji\t感じ\nkanjiru\t感じる\n".utf8)
        )
        let source = StandardConversionCandidateSource(
            userEngine: LayeredConversionEngine(engines: []),
            importedEngine: LayeredConversionEngine(engines: []),
            basicEngine: ConversionEngine(entries: []),
            symbolEngine: ConversionEngine(entries: []),
            systemEngine: system,
            verbInflectionGenerator: VerbInflectionCandidateGenerator(entries: [])
        )
        func texts(exact: Bool) -> [String] {
            source.candidates(for: .init(
                input: "kanji",
                conversionReading: "kanji",
                englishCandidates: ["kanjis"],
                contextualCandidates: ["次"],
                exactReadingOnly: exact
            )).map { $0.storageText }
        }
        let ordinary = texts(exact: false)
        #expect(ordinary.contains("感じる"))
        #expect(ordinary.contains("kanjis"))
        let skk = texts(exact: true)
        #expect(skk.contains("漢字") && skk.contains("感じ"))
        #expect(!skk.contains("感じる"))
        #expect(!skk.contains("kanjis"))
        #expect(!skk.contains("次"))
    }
}

@Suite
struct SKKCompositionEditTests {
    /// Keys deleted from the middle go by their place, not by their letter,
    /// so the capitals left stay where they were
    @Test
    func deletingKeysKeepsTheCapitalsLeft() {
        var keys = SKKComposition(typed: "AaA")
        let removedMiddle = keys.remove(1..<2)
        #expect(removedMiddle)
        #expect(keys.typed == "AA")
        var kaku = SKKComposition(typed: "KaKu")
        let removedLast = kaku.remove(3..<4)
        #expect(removedLast)
        #expect(kaku.typed == "KaK")
        #expect(kaku.okuriganaStart == 2)
        let removedBeyond = kaku.remove(2..<9)
        #expect(!removedBeyond)
        #expect(kaku.typed == "KaK")
    }

    /// The same word from an okuri-ari entry and the ordinary dictionary is
    /// shown once, keeping where it came from both ways
    @Test
    func theSameWordKeepsBothOrigins() throws {
        var composition = SKKComposition(firstLetter: "K")
        for key in "aKu" { composition.type(key) }
        let standard = [Candidate(storageText: "書く", source: .systemDictionary, reading: "kaku")]
        let candidates = SKKCandidateComposer.candidates(
            input: "kaku", composition: composition, standard: standard, okuriAri: { _ in ["書"] }
        )
        #expect(candidates.map(\.storageText) == ["書く"])
        let kaku = try #require(candidates.first)
        #expect(kaku.hasSource(.importedDictionary) && kaku.hasSource(.systemDictionary))
    }
}
