import Foundation

/// The ⌥B search's state: one search text for the bookmark list and the
/// history list, and the one page selected in them. Typing only changes
/// what is searched; the search itself is a `Search` run apart, off the
/// main thread, and its pages are taken only while they are still for what
/// is searched now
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

        /// The pages found in each list, best first; nil once
        /// `isCancelled` tells the search is no longer wanted
        public func run(isCancelled: () -> Bool = { false }) -> BrowserSearchResults? {
            let recencies = index.recencies(from: referenceDate)
            func rank(_ list: BrowserSearchList) -> [BrowserBookmark]? {
                BrowserSearchRanking.rank(
                    index.lists[list],
                    normalizedQueries: request.queries,
                    recencies: recencies[list],
                    isCancelled: isCancelled
                )
            }
            guard let bookmarks = rank(.bookmarks), let history = rank(.history) else {
                return nil
            }
            return BrowserSearchResults(bookmarks: bookmarks, history: history)
        }
    }

    public private(set) var stage: Stage = .inactive
    public private(set) var query = ""
    /// The synced bookmarks and history searched, shared with other
    /// searches; nil until it is loaded
    public private(set) var index: BrowserSearchIndex?
    /// What recency is measured from, fixed while the lists are open
    public private(set) var referenceDate = Date()
    /// The pages found in each list
    public private(set) var results = BrowserSearchResults(bookmarks: [], history: [])
    /// The list whose page is selected; nil with no page in either
    public private(set) var activeList: BrowserSearchList?
    /// The list the user went to last, gone to when no page was selected
    private var preferredList = BrowserSearchList.bookmarks
    /// The page each list is at, which also gives the rows it shows
    private var positions = BrowserSearchLists(bookmarks: 0, history: 0)
    /// Whether the user went to the selected page, and it is not just the
    /// best one found
    public private(set) var isSelectionChosen = false
    /// Whether the keys act on the lists while search text is converted;
    /// with nothing being converted they always do
    public private(set) var operatesListsWhileComposing = false
    /// What is being typed in the input position and not yet committed;
    /// the lists narrow by it as typed, so ASCII searches work without
    /// converting
    public private(set) var composition = ""
    /// What the conversion offers for the composition, such as 利用者 for
    /// `riyousha`, also searched before it is committed
    public private(set) var compositionConversions: [String] = []
    /// What the pages listed were found for; nil before any were
    public private(set) var listedRequest: Request?
    /// Why a list could not be read, in the data `listedRequest` searched
    private var listedLoadErrors = BrowserSearchLists<String?>(bookmarks: nil, history: nil)

    public init() {}

    public var isActive: Bool { stage != .inactive }
    public var isComposing: Bool { !composition.isEmpty }
    /// What the lists are narrowed by
    public var searchText: String { query + composition }

    public var loadError: String? { index?.loadError }

    public var filteredBookmarks: [BrowserBookmark] { results.bookmarks }

    /// Whether the keys act on the lists, not on the conversion
    public var operatesLists: Bool {
        isSearching && (!isComposing || operatesListsWhileComposing)
    }

    /// The input being typed, as the normal conversion holds it, and the
    /// conversions it offers
    public mutating func setComposition(
        _ text: String,
        conversions: [String] = []
    ) {
        guard isSearching else { return }
        // Typing on goes on with the conversion
        if text != composition { operatesListsWhileComposing = false }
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
        operatesListsWhileComposing = false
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

    /// The one page selected in the two lists
    public var selectedBookmark: BrowserBookmark? {
        activeList.flatMap { page(at: positions[$0], in: $0) }
    }

    private func page(at index: Int, in list: BrowserSearchList) -> BrowserBookmark? {
        results[list].indices.contains(index) ? results[list][index] : nil
    }

    /// The page the keys act on in the list, the only one highlighted
    public func highlightedIndex(in list: BrowserSearchList) -> Int? {
        operatesLists && activeList == list ? positions[list] : nil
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

    /// The search to run for what is searched now, nil when the lists are
    /// found for it already, so the same search is never run twice
    public var pendingSearch: Search? {
        guard let request = currentRequest, request != listedRequest,
              let index else { return nil }
        return Search(request: request, index: index, referenceDate: referenceDate)
    }

    /// Lists the pages a search found, only while they are for what is
    /// searched now; pages of an earlier search text or data, or of a
    /// search that ended, are dropped. A page the user went to stays
    /// selected while its own list has it. The best page, selected until
    /// the user goes to another, follows a changed search text and stays
    /// the same page when only the synced data changed
    @discardableResult
    public mutating func applySearchResults(
        _ found: BrowserSearchResults,
        for request: Request
    ) -> Bool {
        guard request == currentRequest else { return false }
        let searchesSameText = listedRequest?.queries == request.queries
        let previousList = activeList
        for list in BrowserSearchList.allCases {
            let isChosen = isSelectionChosen && list == previousList
            let kept = searchesSameText || isChosen
                ? page(at: positions[list], in: list).flatMap { page in
                    found[list].firstIndex { $0.url == page.url }
                }
                : nil
            if isChosen, kept == nil { isSelectionChosen = false }
            positions[list] = kept ?? 0
        }
        results = found
        listedRequest = request
        listedLoadErrors = index?.loadErrors ?? .init(bookmarks: nil, history: nil)
        // A list that has pages again does not take the selection from the
        // one it went to meanwhile
        let first = previousList ?? preferredList
        activeList = [first, first.other].first { !found[$0].isEmpty }
        if activeList != previousList { isSelectionChosen = false }
        return true
    }

    /// Runs the pending search here and lists its pages
    public mutating func searchNow() {
        guard let search = pendingSearch,
              let pages = search.run() else { return }
        applySearchResults(pages, for: search.request)
    }

    /// Moves within the list the keys act on
    public mutating func moveBookmarkSelection(by offset: Int) {
        guard stage == .searching, let activeList,
              let index = LinearCandidateNavigator.index(
                from: positions[activeList],
                offset: offset,
                candidateCount: results[activeList].count
              ) else { return }
        selectBookmark(at: index)
    }

    /// Goes to a page of the list, or of the one the keys act on
    public mutating func selectBookmark(
        at index: Int,
        in list: BrowserSearchList? = nil
    ) {
        guard stage == .searching, let list = list ?? activeList,
              results[list].indices.contains(index) else { return }
        preferredList = list
        activeList = list
        positions[list] = index
        isSelectionChosen = true
    }

    /// Goes to the page of that address in the list; false when that list
    /// has none, whether or not the other does
    public mutating func selectBookmark(
        url: String,
        in list: BrowserSearchList
    ) -> Bool {
        guard let index = results[list].firstIndex(where: { $0.url == url }) else {
            return false
        }
        selectBookmark(at: index, in: list)
        return true
    }

    /// The keys go to the lists, or back to the conversion of the search
    /// text; neither changes what is searched
    public mutating func setOperatesListsWhileComposing(_ operates: Bool) {
        operatesListsWhileComposing = operates && isSearching && isComposing
    }

    /// Why a list has no page: nothing synced from the extension yet,
    /// files that could not be read, a synced list with nothing in it, or
    /// no page matching the query. Nothing is told before the first search
    /// has found its pages
    public func emptyMessage(in list: BrowserSearchList) -> String? {
        guard stage == .searching, listedRequest != nil,
              results[list].isEmpty, let index else {
            return nil
        }
        if let loadError = index.loadErrors[list] { return loadError }
        // The search text is in the input position, so it is not repeated
        let isListEmpty = index.lists[list].isEmpty
        return switch list {
        case .bookmarks:
            isListEmpty ? Self.syncedButEmptyMessage : Self.noMatchMessage
        case .history:
            isListEmpty ? Self.pagesSyncedButEmptyMessage : Self.pagesNoMatchMessage
        }
    }

    /// Why no bookmark is listed
    public var emptyMessage: String? { emptyMessage(in: .bookmarks) }

    /// Whether the list has a panel: not once a search found no page in it.
    /// It goes by the last search done, so one still running neither closes
    /// nor opens a list
    public func isListShown(_ list: BrowserSearchList) -> Bool {
        isAwaitingFirstResults || (isSearching
            && (!results[list].isEmpty || listedLoadErrors[list] != nil))
    }

    /// Shown in place of pages when the list could not be searched at all:
    /// nothing synced yet, or files that could not be read
    public func loadErrorMessage(in list: BrowserSearchList) -> String? {
        results[list].isEmpty ? listedLoadErrors[list] : nil
    }

    /// Whether the panels are still waiting for the first pages
    public var isAwaitingFirstResults: Bool {
        stage == .loadingBookmarks || (stage == .searching && listedRequest == nil)
    }

    public static let notSyncedMessage =
        "Chrome拡張機能からまだ同期されていません"
    public static let noMatchMessage = "一致するブックマークがありません"
    public static let syncedButEmptyMessage =
        "同期済みのブックマークが0件です"
    public static let unreadableMessage = "ブックマークを読み込めません"
    public static let historyNotSyncedMessage =
        "閲覧履歴はまだ同期されていません"
    public static let pagesNoMatchMessage = "一致する閲覧履歴がありません"
    public static let pagesSyncedButEmptyMessage =
        "同期済みの閲覧履歴が0件です"
    public static let historyUnreadableMessage = "閲覧履歴を読み込めません"

    /// The rows the list shows
    public func pageRange(in list: BrowserSearchList, pageSize: Int) -> Range<Int> {
        LinearCandidateNavigator.pageRange(
            containing: positions[list],
            pageSize: pageSize,
            candidateCount: results[list].count
        )
    }

    /// Ends the search; the shared index stays for the next one
    public mutating func reset() {
        stage = .inactive
        query = ""
        composition = ""
        compositionConversions = []
        index = nil
        results = BrowserSearchResults(bookmarks: [], history: [])
        activeList = nil
        preferredList = .bookmarks
        positions = BrowserSearchLists(bookmarks: 0, history: 0)
        isSelectionChosen = false
        operatesListsWhileComposing = false
        listedRequest = nil
        listedLoadErrors = BrowserSearchLists(bookmarks: nil, history: nil)
    }

    public static func == (left: Self, right: Self) -> Bool {
        left.stage == right.stage && left.query == right.query
            && left.index?.generation == right.index?.generation
            && left.referenceDate == right.referenceDate
            && left.results == right.results
            && left.activeList == right.activeList
            && left.preferredList == right.preferredList
            && left.positions == right.positions
            && left.isSelectionChosen == right.isSelectionChosen
            && left.operatesListsWhileComposing == right.operatesListsWhileComposing
            && left.composition == right.composition
            && left.compositionConversions == right.compositionConversions
            && left.listedRequest == right.listedRequest
    }
}
