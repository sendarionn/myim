public enum CandidateSelectionReading {
    public static func resolve(
        conversionReading: String,
        originalInput: String
    ) -> String {
        if conversionReading.isEmpty || isSymbolInput(originalInput) {
            return originalInput
        }
        return conversionReading
    }

    /// The history keys a selection is learned under and ranked by, so
    /// recording and lookup normalize the reading the same way
    public static func historyReadings(for reading: String) -> [String] {
        if isSymbolInput(reading) { return [reading] }
        return RomajiCanonicalizer.dictionaryLookupInputs(from: reading)
    }

    private static func isSymbolInput(_ input: String) -> Bool {
        !JapaneseSymbolConverter.candidates(for: input).isEmpty
    }
}
