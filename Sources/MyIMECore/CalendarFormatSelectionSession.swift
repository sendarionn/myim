public struct CalendarFormatCandidate: Equatable, Sendable {
    public let value: String
    public let preferenceID: String?

    public init(value: String, preferenceID: String? = nil) {
        self.value = value
        self.preferenceID = preferenceID
    }
}

public struct CalendarFormatSelectionSession: Equatable, Sendable {
    public private(set) var candidates: [CalendarFormatCandidate]?
    public private(set) var selectedIndex: Int?
    public private(set) var isActive = false
    /// The range the formats are made for, kept for going back to the
    /// calendar; nil for the formats of one day
    public private(set) var range: CalendarDateRangeSelection?

    public init() {}

    public var isSelectingFormat: Bool {
        candidates != nil
    }

    public var selectedCandidate: CalendarFormatCandidate? {
        guard let candidates, let selectedIndex,
              candidates.indices.contains(selectedIndex) else {
            return nil
        }
        return candidates[selectedIndex]
    }

    public mutating func beginCalendarSelection() {
        candidates = nil
        selectedIndex = nil
        range = nil
        isActive = true
    }

    public mutating func beginFormatLoading() {
        candidates = []
        selectedIndex = nil
        range = nil
    }

    public mutating func beginFormatLoading(for range: CalendarDateRangeSelection) {
        candidates = []
        selectedIndex = nil
        self.range = range
    }

    /// Whether formats arriving for `range` belong to the current request;
    /// requests made before going back to the calendar are stale
    public func accepts(formatsFor range: CalendarDateRangeSelection) -> Bool {
        isActive && isSelectingFormat && self.range == range
    }

    /// Leaves the formats for the calendar, returning the range to show again
    public mutating func returnToRangeSelection() -> CalendarDateRangeSelection? {
        guard isActive, let range else { return nil }
        candidates = nil
        selectedIndex = nil
        return range
    }

    public mutating func replaceCandidates(
        _ candidates: [CalendarFormatCandidate],
        ranks: [String: Int] = [:]
    ) {
        let preferenceIDs = candidates.map { $0.preferenceID ?? "" }
        self.candidates = CandidateRecencyOrderer.orderedIndices(
            preferenceIDs,
            ranks: ranks
        ).map { candidates[$0] }
        selectedIndex = nil
    }

    public mutating func select(index: Int?) {
        guard let index else {
            selectedIndex = nil
            return
        }
        guard let candidates, candidates.indices.contains(index) else {
            return
        }
        selectedIndex = index
    }

    @discardableResult
    public mutating func moveSelection(by offset: Int) -> Int? {
        guard let candidates else { return nil }
        let nextIndex = LinearCandidateNavigator.index(
            from: selectedIndex,
            offset: offset,
            candidateCount: candidates.count
        )
        selectedIndex = nextIndex
        return nextIndex
    }

    public func pageRange(pageSize: Int) -> Range<Int> {
        LinearCandidateNavigator.pageRange(
            containing: selectedIndex,
            pageSize: pageSize,
            candidateCount: candidates?.count ?? 0
        )
    }

    public mutating func reset() {
        candidates = nil
        selectedIndex = nil
        range = nil
        isActive = false
    }
}
