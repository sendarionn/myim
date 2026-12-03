import Testing
@testable import MyIMECore

/// Words kept as typed among romaji typed together with them
@Suite
struct LiveConversionLetterSplitterTests {
    /// The parts as `kept|romaji|…`, kept words in brackets
    private func split(_ letters: String, isLast: Bool = true) -> String? {
        let converter = RomajiConverter()
        return LiveConversionLetterSplitter.parts(of: letters, isLast: isLast) {
            LiveConversionInput.readsAsRomaji($0, isLast: $1, converter: converter)
        }?.map { $0.isRomaji ? $0.text : "[\($0.text)]" }.joined(separator: "|")
    }

    @Test(arguments: [
        ("iPhonewokatta", "[iPhone]|wokatta"),
        ("ChatGPTwotukau", "[ChatGPT]|wotukau"),
        ("APIwotukau", "[API]|wotukau"),
        ("ChatGPTtukau", "[ChatGPT]|tukau"),
        ("Macmokatta", "[Mac]|mokatta"),
        ("watashinoMacdesu", "watashino|[Mac]|desu"),
        ("iPhonewokattekaraMacmohosii", "[iPhone]|wokattekara|[Mac]|mohosii"),
        ("kinouiPadwokatta", "kinou|[iPad]|wokatta"),
        ("GitHubdeYouTubewomiru", "[GitHub]|de|[YouTube]|womiru")
    ])
    func keepsWordsAndReadsTheRestAsRomaji(_ letters: String, _ expected: String) {
        #expect(split(letters) == expected)
    }

    /// Capitals alone do not make a word of romaji
    @Test(arguments: ["Kyou", "Kyouha", "KYOUHA", "kyouha", "Konnichiha"])
    func romajiWithCapitalsStaysRomaji(_ letters: String) {
        #expect(split(letters) == nil)
    }

    /// Unsure where a word ends, nothing is split, and the letters are kept
    /// as they were before
    @Test(arguments: ["iphonewokatta", "iPhone", "ChatGPT", "Pythonxq"])
    func unsureLettersAreNotSplit(_ letters: String) {
        #expect(split(letters) == nil)
    }

    /// While typed, the parts change as the letters show where the word ends
    @Test
    func thePartsFollowTheLettersAsTheyAreTyped() {
        #expect(split("iPhonew") == nil)
        #expect(split("iPhonewo") == "[iPhone]|wo")
        #expect(split("iPhonewok") == "[iPhone]|wok")
        #expect(split("APIw") == "[API]|w")
        // Not yet the end of the letters, ky is not romaji
        #expect(split("APIky", isLast: false) == nil)
    }
}
