import Testing
@testable import MyIMECore

@Suite
struct UserDictionarySourceReadingTests {
    private let entries = [
        DictionaryEntry(input: "ichi", candidates: ["一", "市"]),
        DictionaryEntry(input: "hito", candidates: ["一", "人"]),
        DictionaryEntry(input: "ichiban", candidates: ["一番"])
    ]

    /// 一 removed while ichi is typed goes from ichi only; hito keeps it
    @Test
    func onlyTheRegistrationOfTheReadingTypedIsRemoved() {
        let readings = UserDictionaryEditor.sourceReadings(of: "一", typedReading: "ichi", in: entries)
        #expect(readings == ["ichi"])
        let removed = UserDictionaryEditor.removing(candidate: "一", matchingReadings: readings, from: entries)
        #expect(removed.first { $0.input == "ichi" }?.candidates == ["市"])
        #expect(removed.first { $0.input == "hito" }?.candidates == ["一", "人"])
    }

    /// A completion is found by the reading it begins with
    @Test
    func aCompletionIsFoundByItsLongerReading() {
        #expect(UserDictionaryEditor.sourceReadings(of: "一番", typedReading: "ichi", in: entries) == ["ichiban"])
        #expect(UserDictionaryEditor.sourceReadings(of: "一", typedReading: "tsuki", in: entries).isEmpty)
    }

    /// Spelled another way, the reading typed is the same
    @Test
    func readingsAreComparedInTheirCanonicalSpelling() {
        let tsu = [DictionaryEntry(input: "tsuki", candidates: ["月"])]
        #expect(UserDictionaryEditor.sourceReadings(of: "月", typedReading: "tuki", in: tsu) == ["tsuki"])
    }
}
