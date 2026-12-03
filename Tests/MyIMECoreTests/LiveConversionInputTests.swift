import Testing
@testable import MyIMECore

@Suite
struct LiveConversionInputTests {
    private func read(_ typed: String) -> String {
        LiveConversionInput.elements(for: typed).map(\.text).joined()
    }

    @Test
    func hyphensAfterRomajiAreLongVowels() {
        #expect(read("ko-hi-") == "ko" + "ー" + "hi" + "ー")
        #expect(read("su-pa-sutando") == "su" + "ー" + "pa" + "ー" + "sutando")
    }

    @Test
    func commasAndPeriodsAfterRomajiArePunctuation() {
        #expect(read("watashiha,kyoumo") == "watashiha、kyoumo")
        #expect(read("ame.") == "ame。")
        #expect(read("ko-hi-.") == "ko" + "ー" + "hi" + "ー。")
    }

    @Test
    func numbersAndOtherWordsKeepTheirSymbols() {
        #expect(read("3.14") == "3.14")
        #expect(read("1,000") == "1,000")
        #expect(read("example.com") == "example.com")
        #expect(read("1-2") == "1-2")
    }

    @Test
    func aReadingWithLettersLeftInsideIsNotAConversion() {
        #expect(LiveConversionInput.reading("こーひー") == .converted)
        #expect(LiveConversionInput.reading("かk") == .typingRomaji)
        #expect(LiveConversionInput.reading("えぁmpぇ.こm") == .notRomaji)
    }

    /// Romaji is read in lower case, as ordinary conversion reads it, and
    /// the letters keep their case where they are not romaji
    @Test
    func capitalsAreReadAsRomaji() {
        #expect(read("Kyou") == "kyou")
        #expect(read("KYOUHA") == "kyouha")
        // A word typed together with romaji is kept and the romaji read
        #expect(LiveConversionInput.elements(for: "iPhonewo")
            == [.init(text: "iPhone", isRomaji: false),
                .init(text: "w", isRomaji: true), .init(text: "o", isRomaji: true)])
    }

    /// A word that is not romaji is kept as typed, and the reading around
    /// it is still converted
    @Test
    func wordsThatAreNotRomajiAreKeptAsTyped() {
        let elements = LiveConversionInput.elements(for: "example.com!kyou")
        #expect(elements.first == .init(text: "example", isRomaji: false))
        #expect(LiveConversionInput.reading("example.com!きょう", elements: elements) == .converted)
        #expect(LiveConversionInput.reading("iPhoneをかった", elements: [
            .init(text: "iPhone", isRomaji: false)
        ]) == .converted)
    }

    /// An n before a digit or symbol is ん, which the converter would leave
    /// waiting for the letter after it
    @Test
    func anNBeforeWhatIsNotALetterIsMoraic() {
        #expect(read("nihon2026") == "nihonn2026")
        #expect(read("nihonn2026") == "nihonn2026")
        #expect(read("kyou!tenki") == "kyou!tenki")
    }

    @Test
    func onlyLettersAreReadAsRomaji() {
        let elements = LiveConversionInput.elements(for: "ko-")
        #expect(elements.map(\.isRomaji) == [true, true, false])
    }

    /// ん before な行 is nn in both conversions: the converter, which reads
    /// nn as ん, is given ん as nn and the n of な行 after it; an n after an
    /// n at the end waits for the vowel
    @Test
    func nBeforeNaRowReadsAsInOrdinaryConversion() {
        let romaji = RomajiConverter()
        let cases: [(String, String)] = [
            ("konna", "こんな"), ("kanni", "かんに"), ("kanno", "かんの"),
            ("henkanno", "へんかんの"), ("raibuhenkanno", "らいぶへんかんの"),
            ("raibuhenkannno", "らいぶへんかんんの"), ("kan'no", "かんの"),
            ("kan", "かん"), ("kann", "かん"), ("kantann", "かんたん")
        ]
        for (typed, kana) in cases {
            #expect(romaji.hiragana(from: typed) == kana, "\(typed)")
        }
        #expect(read("konna") == "konnna")
        #expect(read("kann") == "kann")
        #expect(read("kanno") == "kannno")
        #expect(read("kan'no") == "kannno")
        #expect(read("raibuhenkannno") == "raibuhenkannnnno")
    }

    /// Counted from the letters, as live conversion starts at 15 kana
    @Test
    func kanaAreCountedWithoutTheConverter() {
        #expect(LiveConversionInput.kanaCount(of: "ki") == 1)
        #expect(LiveConversionInput.kanaCount(of: "kyouhaii") == 6)
        #expect(LiveConversionInput.kanaCount(of: "kyouhaiitenkidakaradekakeru") == 16)
        // Romaji still being typed and a word that is not romaji
        #expect(LiveConversionInput.kanaCount(of: "kyouk") == 3)
        #expect(LiveConversionInput.kanaCount(of: "iPhone,wokatta") == 4)
        #expect(LiveConversionInput.kanaCount(of: "ko-hi-") == 4)
        #expect(LiveConversionInput.kanaCount(of: "3.14") == 0)
    }
}

@Suite
struct LiveConversionMixedLetterTests {
    @Test
    func wordsTypedTogetherWithRomajiAreKeptAndTheRestIsRomaji() {
        let elements = LiveConversionInput.elements(for: "iPhonewokatta")
        #expect(elements.first == .init(text: "iPhone", isRomaji: false))
        #expect(elements.dropFirst().allSatisfy { $0.isRomaji })
        #expect(elements.dropFirst().map(\.text).joined() == "wokatta")
        // Nothing is lost or repeated
        #expect(elements.map(\.text).joined() == "iPhonewokatta")
    }

    /// The kana of the romaji around a word count toward starting live
    /// conversion
    @Test
    func theRomajiAroundAWordIsCounted() {
        #expect(LiveConversionInput.kanaCount(of: "iPhonewokatta") == 4)
        #expect(LiveConversionInput.kanaCount(of: "APIwotukau") == 4)
        #expect(LiveConversionInput.kanaCount(of: "Kyouha") == 4)
    }

    /// Digits and symbols between keep their own handling
    @Test
    func digitsAndSymbolsStayAsBefore() {
        let elements = LiveConversionInput.elements(for: "iPhone15wo3daikatta.")
        #expect(elements.first == .init(text: "iPhone", isRomaji: false))
        #expect(elements.last == .init(text: "。", isRomaji: false))
        #expect(elements.map(\.text).joined().hasPrefix("iPhone15"))
    }
}

@Suite
struct LiveConversionAutoStartTests {
    /// Live conversion starts by itself at 12 kana, counted from the kana
    /// the letters read as, not the letters
    @Test
    func startsAtTwelveKana() {
        #expect(LiveConversionInput.autoStartKanaCount == 12)
        // きょうはいいてんきです: 11
        #expect(LiveConversionInput.kanaCount(of: "kyouhaiitenkidesu") == 11)
        #expect(!LiveConversionInput.reachesAutoStart("kyouhaiitenkidesu"))
        // きょうはいいてんきですね: 12
        #expect(LiveConversionInput.reachesAutoStart("kyouhaiitenkidesune"))
        // The letters an SKK conversion holds, in lower case without its marks
        #expect(LiveConversionInput.reachesAutoStart("kakunohamuzukashiidesune"))
        // Words kept as typed count no kana
        #expect(!LiveConversionInput.reachesAutoStart("iPhonewokattakedo"))
    }
}
