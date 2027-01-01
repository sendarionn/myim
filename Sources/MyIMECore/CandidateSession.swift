public struct CandidateSession: Equatable, Sendable {
    private var selection = CandidateSelectionState<Candidate>()
    public private(set) var unfilteredCandidates: [Candidate]?

    public init() {}

    public var candidates: [Candidate] {
        get { selection.values }
        set { selection.values = newValue }
    }

    public var candidateTexts: [String] {
        selection.values.map(\.storageText)
    }

    public var selectedIndex: Int? {
        get { selection.selectedIndex }
        set { selection.selectedIndex = newValue }
    }

    public var selectedCandidate: Candidate? {
        selection.selectedValue
    }

    public mutating func reset() {
        selection.reset()
    }

    /// `reconversionOriginal` is listed first once there are candidates to
    /// choose from, and stays there when later ones leave none
    public mutating func replace(
        with candidates: [Candidate],
        input: String,
        reading: String,
        reconversionOriginal: String? = nil,
        conversionSuffix: String = ""
    ) {
        let selected = selectedCandidate
        let listedOriginal = (unfilteredCandidates ?? selection.values)
            .contains(where: \.isReconversionOriginal)
        let byText = Dictionary(
            candidates.map { ($0.storageText, $0) },
            uniquingKeysWith: { first, second in
                first.mergingOrigins(from: second)
            }
        )
        let texts = candidates.map(\.storageText)
        let protected = Set(candidates.filter {
            $0.hasAttribute(.preservesLongVowelNotation)
        }.map(\.storageText))
        let matched = input == "-"
            ? texts
            : LongVowelNotationCandidateFilter.candidates(
                texts,
                for: reading,
                preserving: protected
            )
        var orderedTexts = matched
        if input == "-", let index = orderedTexts.firstIndex(of: "ー") {
            orderedTexts.remove(at: index)
            orderedTexts.insert("ー", at: 0)
        }
        var values = orderedTexts.compactMap { byText[$0] }
        if let reconversionOriginal, listedOriginal || !values.isEmpty {
            values = Candidate.listing(
                reconversionOriginal: reconversionOriginal,
                firstIn: values,
                conversionSuffix: conversionSuffix
            )
        }
        selection.values = values
        if let selected {
            // A kept original can have the same text as another candidate
            // that commits something else
            selection.selectedIndex = values.firstIndex {
                $0.isReconversionOriginal == selected.isReconversionOriginal
                    && ($0.isReconversionOriginal
                        || $0.storageText == selected.storageText)
            } ?? values.firstIndex { $0.storageText == selected.storageText }
        } else if selection.selectedIndex != nil {
            selection.selectedIndex = nil
        }
    }

    public mutating func insert(_ candidate: Candidate, at index: Int) {
        selection.values.insert(candidate, at: index)
    }

    public mutating func beginFiltering() {
        if unfilteredCandidates == nil {
            unfilteredCandidates = selection.values
        }
    }

    /// Candidates replaced while filtering become what is filtered
    public mutating func rebaseFiltering() {
        if unfilteredCandidates != nil {
            unfilteredCandidates = selection.values
        }
    }

    public mutating func applyFilteredTexts(_ texts: [String]) {
        guard let unfilteredCandidates else { return }
        // A kept original and another candidate of the same text stay two
        var byText = Dictionary(grouping: unfilteredCandidates, by: \.storageText)
        selection.values = texts.compactMap { text in
            guard byText[text]?.isEmpty == false else { return nil }
            return byText[text]?.removeFirst()
        }
        selection.selectedIndex = nil
    }

    @discardableResult
    public mutating func restoreUnfilteredCandidates() -> Bool {
        guard let unfilteredCandidates else { return false }
        selection.values = unfilteredCandidates
        selection.selectedIndex = nil
        return true
    }

    public mutating func clearFilterBackup() {
        unfilteredCandidates = nil
    }
}
