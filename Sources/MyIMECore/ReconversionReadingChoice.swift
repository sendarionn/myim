/// The typed inputs a reconverted text may have come from, such as `aku`
/// and `hiraku` for 開く, offered before converting so the one meant is
/// chosen rather than the first found
public struct ReconversionReadingChoice: Equatable, Sendable {
    public enum Start: Equatable, Sendable {
        /// Nothing reads as the text; it is left as it is
        case none
        /// One input, converted at once as before
        case reconvert(String)
        /// Several inputs to choose from first
        case choose(ReconversionReadingChoice)
    }

    public let readings: [String]
    public private(set) var selectedIndex = 0

    private init(readings: [String]) {
        self.readings = readings
    }

    /// The same input found in several dictionaries is offered once, in
    /// the order the dictionaries were looked up; kana readings, as
    /// imported SKK dictionaries key words, are offered as their romaji
    public static func start(readings: [String]) -> Start {
        var seen = Set<String>()
        let unique = readings.compactMap(typedInput(from:)).filter {
            seen.insert($0).inserted
        }
        switch unique.count {
        case 0: return .none
        case 1: return .reconvert(unique[0])
        default: return .choose(Self(readings: unique))
        }
    }

    /// The romaji typed for a reading: a romaji reading as it is, and a
    /// kana one only as romaji that myim reads back as the same kana, which
    /// finds the kana-keyed entry too, or nil
    private static func typedInput(from reading: String) -> String? {
        guard !reading.isEmpty else { return nil }
        if reading.allSatisfy(\.isASCII) { return reading }
        guard let romaji = KanaReadingDictionaryKey.value(from: reading),
              RomajiConverter().hiragana(from: romaji) == reading else {
            return nil
        }
        return romaji
    }

    public var selectedReading: String {
        readings[selectedIndex]
    }

    /// Moves round the inputs, as Tab does among candidates
    public mutating func move(by offset: Int) {
        selectedIndex = ((selectedIndex + offset) % readings.count
            + readings.count) % readings.count
    }

    @discardableResult
    public mutating func select(_ index: Int) -> Bool {
        guard readings.indices.contains(index) else { return false }
        selectedIndex = index
        return true
    }
}
