import Foundation

/// The ⌥B search's state. Typing only changes what is searched; the search
/// itself is a `Search` run apart, off the main thread, and its pages are
/// taken only while they are still for what is searched now
public struct BookmarkSearchSession: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case inactive
        case loadingBookmarks
        case searching
    }

    /// What one search is for: the folded search texts, the version of
    /// the synced data and the date recency is measured from. The same
    /// request gives the same pages
    public struct Request: Equatable, Sendable {
        public let queries: [String]
        public let generation: UInt64
        public let referenceDate: Date
    }

    /// A search to run, on any thread
    public struct Search: Sendable {
        public let request: Request
        public let index: BrowserSearchIndex
        public let referenceDate: Date

        /// The same search texts in another version of the synced data
        public func rebased(on index: BrowserSearchIndex) -> Search {
            guard index.generation != self.index.generation else { return self }
            return Search(
                request: Request(
                    queries: request.queries,
                    generation: index.generation,
                    referenceDate: referenceDate
                ),
                index: index,
                referenceDate: referenceDate
            )
        }

        /// The pages found, best first; nil once `isCancelled` tells the
        /// search is no longer wanted
        public func run(isCancelled: () -> Bool = { false }) -> [BrowserBookmark]? {
            BrowserSearchRanking.rank(
                index.pages,
                normalizedQueries: request.queries,
                recencies: index.recencies(from: referenceDate),
                isCancelled: isCancelled
            )
        }
    }

    public private(set) var stage: Stage = .inactive
    public private(set) var query = ""
    /// The synced bookmarks and history searched, shared with other
    /// searches; nil until it is loaded
    public private(set) var index: BrowserSearchIndex?
    /// What recency is measured from, fixed while the list is open
    public private(set) var referenceDate = Date()
    /// The pages found, bookmarks and history alike; the name is kept from
    /// when only bookmarks were searched
    public private(set) var filteredBookmarks: [BrowserBookmark] = []
    public private(set) var selectedBookmarkIndex: Int?
    /// What is being typed in the input position and not yet committed;
    /// the list narrows by it as typed, so ASCII searches work without
    /// converting
    public private(set) var composition = ""
    /// What the conversion offers for the composition, such as 利用者 for
    /// `riyousha`, also searched before it is committed
    public private(set) var compositionConversions: [String] = []
    /// What the pages listed were found for; nil before any were
    public private(set) var listedRequest: Request?

    public init() {}

    public var isActive: Bool { stage != .inactive }
    public var isComposing: Bool { !composition.isEmpty }
    /// What the list is narrowed by
    public var searchText: String { query + composition }

    public var loadError: String? { index?.loadError }
    public var isHistorySynced: Bool { index?.isHistorySynced ?? false }

    /// The input being typed, as the normal conversion holds it, and the
    /// conversions it offers
    public mutating func setComposition(
        _ text: String,
        conversions: [String] = []
    ) {
        guard isSearching else { return }
        composition = text
        compositionConversions = text.isEmpty ? [] : conversions
    }

    /// Text the normal conversion committed, added to the query instead of
    /// the document
    public mutating func appendToQuery(_ text: String) {
        guard isSearching, !text.isEmpty else { return }
        query += text
    }

    /// What was being typed is committed as `text`: one change, so it is
    /// searched once
    public mutating func commitComposition(_ text: String) {
        guard isSearching else { return }
        composition = ""
        compositionConversions = []
        query += text
    }

    /// Deletes the last character of the query
    public mutating func deleteBackward() {
        guard isSearching, !query.isEmpty else { return }
        query.removeLast()
    }

    public mutating func updateQuery(_ query: String) {
        guard isSearching else { return }
        self.query = query
    }

    public var isSearching: Bool {
        stage == .loadingBookmarks || stage == .searching
    }

    public var selectedBookmark: BrowserBookmark? {
        guard let selectedBookmarkIndex,
              filteredBookmarks.indices.contains(selectedBookmarkIndex) else {
            return nil
        }
        return filteredBookmarks[selectedBookmarkIndex]
    }

    public mutating func begin(now: Date = Date()) {
        reset()
        stage = .loadingBookmarks
        referenceDate = now
    }

    /// The synced data to search; a later version of it replaces the one
    /// searched, while an earlier one arriving late is ignored
    public mutating func replaceIndex(_ index: BrowserSearchIndex) {
        guard isSearching else { return }
        if let current = self.index, current.generation >= index.generation {
            return
        }
        self.index = index
        stage = .searching
    }

    public mutating func replaceBookmarks(_ bookmarks: [BrowserBookmark]) {
        replaceContents(bookmarks: bookmarks, history: nil)
    }

    /// Both lists as synced; nil for one the extension has not synced.
    /// Searched at once, for tests and callers without a thread of their own
    public mutating func replaceContents(
        bookmarks: [BrowserBookmark]?,
        history: [BrowserBookmark]?,
        now: Date? = nil
    ) {
        guard isSearching else { return }
        if let now { referenceDate = now }
        replaceIndex(BrowserSearchIndex(bookmarks: bookmarks, history: history))
        searchNow()
    }

    public mutating func failLoading(_ message: String) {
        guard stage == .loadingBookmarks else { return }
        replaceIndex(.failed(message))
        searchNow()
    }

    /// What is searched now; nil before the data is loaded
    public var currentRequest: Request? {
        guard stage == .searching, let index else { return nil }
        // The typed text or any of its conversions after the query
        let searches = [searchText] + compositionConversions.map { query + $0 }
        return Request(
            queries: BrowserSearchRanking.normalizedQueries(searches),
            generation: index.generation,
            referenceDate: referenceDate
        )
    }

    /// Whether the pages listed are the ones found for what is searched now
    public var isListCurrent: Bool {
        listedRequest != nil && listedRequest == currentRequest
    }

    /// The search to run for what is searched now, nil when the list is
    /// found for it already, so the same search is never run twice
    public var pendingSearch: Search? {
        guard let request = currentRequest, request != listedRequest,
              let index else { return nil }
        return Search(request: request, index: index, referenceDate: referenceDate)
    }

    /// Lists the pages a search found, only while they are for what is
    /// searched now; pages of an earlier search text or data, or of a
    /// search that ended, are dropped. The first page is selected
    @discardableResult
    public mutating func applySearchResults(
        _ pages: [BrowserBookmark],
        for request: Request
    ) -> Bool {
        guard request == currentRequest else { return false }
        filteredBookmarks = pages
        listedRequest = request
        selectedBookmarkIndex = pages.isEmpty ? nil : 0
        return true
    }

    /// Runs the pending search here and lists its pages
    public mutating func searchNow() {
        guard let search = pendingSearch,
              let pages = search.run() else { return }
        applySearchResults(pages, for: search.request)
    }

    public mutating func moveBookmarkSelection(by offset: Int) {
        guard stage == .searching else { return }
        selectedBookmarkIndex = LinearCandidateNavigator.index(
            from: selectedBookmarkIndex,
            offset: offset,
            candidateCount: filteredBookmarks.count
        )
    }

    public mutating func selectBookmark(at index: Int?) {
        guard stage == .searching else { return }
        guard let index else {
            selectedBookmarkIndex = nil
            return
        }
        guard filteredBookmarks.indices.contains(index) else { return }
        selectedBookmarkIndex = index
    }

    /// Why no bookmark is listed: nothing synced from the extension yet, a
    /// synced list with no bookmarks, or no bookmark matching the query.
    /// Nothing is told before the first search has found its pages
    public var emptyMessage: String? {
        guard stage == .searching, listedRequest != nil,
              filteredBookmarks.isEmpty, let index else {
            return nil
        }
        // The search text is in the input position, so it is not repeated.
        // Without synced history, the messages are the bookmarks' as before
        guard index.isHistorySynced else {
            if let loadError = index.loadError { return loadError }
            return index.bookmarkCount == 0 ? Self.syncedButEmptyMessage : Self.noMatchMessage
        }
        return index.bookmarkCount == 0 && index.historyCount == 0
            ? Self.pagesSyncedButEmptyMessage
            : Self.pagesNoMatchMessage
    }

    /// Whether the panel is still waiting for the first pages
    public var isAwaitingFirstResults: Bool {
        stage == .loadingBookmarks || (stage == .searching && listedRequest == nil)
    }

    public static let notSyncedMessage =
        "Chrome拡張機能からまだ同期されていません"
    public static let noMatchMessage = "一致するブックマークがありません"
    public static let syncedButEmptyMessage =
        "同期済みのブックマークが0件です"
    public static let pagesNoMatchMessage = "一致するページがありません"
    public static let pagesSyncedButEmptyMessage =
        "同期済みのブックマークと閲覧履歴が0件です"

    public func bookmarkPageRange(pageSize: Int) -> Range<Int> {
        LinearCandidateNavigator.pageRange(
            containing: selectedBookmarkIndex,
            pageSize: pageSize,
            candidateCount: filteredBookmarks.count
        )
    }

    /// Ends the search; the shared index stays for the next one
    public mutating func reset() {
        stage = .inactive
        query = ""
        composition = ""
        compositionConversions = []
        index = nil
        filteredBookmarks = []
        selectedBookmarkIndex = nil
        listedRequest = nil
    }

    public static func == (left: Self, right: Self) -> Bool {
        left.stage == right.stage && left.query == right.query
            && left.index?.generation == right.index?.generation
            && left.referenceDate == right.referenceDate
            && left.filteredBookmarks == right.filteredBookmarks
            && left.selectedBookmarkIndex == right.selectedBookmarkIndex
            && left.composition == right.composition
            && left.compositionConversions == right.compositionConversions
            && left.listedRequest == right.listedRequest
    }
}
