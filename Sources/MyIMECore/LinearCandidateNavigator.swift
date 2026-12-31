public enum LinearCandidateNavigator {
    public static func pageRange(
        containing index: Int?,
        pageSize: Int,
        candidateCount: Int
    ) -> Range<Int> {
        guard pageSize > 0, candidateCount > 0 else { return 0..<0 }
        let boundedIndex = min(max(index ?? 0, 0), candidateCount - 1)
        let start = boundedIndex / pageSize * pageSize
        return start..<min(start + pageSize, candidateCount)
    }

    /// The candidate of the same row on the next or previous page, or the
    /// last one of a shorter page; nil at either end, where pages do not wrap
    public static func index(
        turningPageFrom currentIndex: Int?,
        by offset: Int,
        pageSize: Int,
        candidateCount: Int
    ) -> Int? {
        guard pageSize > 0, candidateCount > 0, offset != 0 else { return nil }
        let current = min(max(currentIndex ?? 0, 0), candidateCount - 1)
        let page = current / pageSize + offset
        guard page >= 0, page * pageSize < candidateCount else { return nil }
        return min(page * pageSize + current % pageSize, candidateCount - 1)
    }

    public static func index(
        from currentIndex: Int?,
        offset: Int,
        candidateCount: Int
    ) -> Int? {
        guard candidateCount > 0, offset != 0 else { return nil }
        guard let currentIndex,
              (0..<candidateCount).contains(currentIndex) else {
            return offset > 0 ? 0 : candidateCount - 1
        }
        return (
            currentIndex + offset + candidateCount
        ) % candidateCount
    }
}
