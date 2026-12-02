import Foundation

public struct BookmarkSearchSession: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case inactive
        case loadingBookmarks
        case searching
    }

    public private(set) var stage: Stage = .inactive
    public private(set) var query = ""
    public private(set) var loadError: String?
    public private(set) var bookmarks: [BrowserBookmark] = []
    /// Pages from the synced browsing history, newest visit first
    public private(set) var history: [BrowserBookmark] = []
    /// Whether the extension has synced any history at all
    public private(set) var isHistorySynced = false
    /// What recency is measured from, fixed while the list is open
    public private(set) var referenceDate = Date()
    private var indexedPages: [BrowserSearchRanking.Indexed] = []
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

    public init() {}

    public var isActive: Bool { stage != .inactive }
    public var isComposing: Bool { !composition.isEmpty }
    /// What the list is narrowed by
    public var searchText: String { query + composition }

    /// The input being typed, as the normal conversion holds it, and the
    /// conversions it offers
    public mutating func setComposition(
        _ text: String,
        conversions: [String] = []
    ) {
        let conversions = text.isEmpty ? [] : conversions
        guard isSearching,
              composition != text || compositionConversions != conversions else {
            return
        }
        composition = text
        compositionConversions = conversions
        refilter()
    }

    /// Text the normal conversion committed, added to the query instead of
    /// the document
    public mutating func appendToQuery(_ text: String) {
        guard isSearching, !text.isEmpty else { return }
        query += text
        refilter()
    }

    /// Deletes the last character of the query
    public mutating func deleteBackward() {
        guard isSearching, !query.isEmpty else { return }
        query.removeLast()
        refilter()
    }

    private mutating func refilter() {
        if stage == .searching {
            applyQuery(preserving: nil)
        }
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

    public mutating func begin() {
        reset()
        stage = .loadingBookmarks
    }

    public mutating func replaceBookmarks(_ bookmarks: [BrowserBookmark]) {
        replaceContents(bookmarks: bookmarks, history: isHistorySynced ? history : nil)
    }

    /// Both lists as synced; nil for one the extension has not synced
    public mutating func replaceContents(
        bookmarks: [BrowserBookmark]?,
        history: [BrowserBookmark]?,
        now: Date = Date()
    ) {
        guard stage == .loadingBookmarks || stage == .searching else { return }
        loadError = bookmarks == nil ? Self.notSyncedMessage : nil
        self.bookmarks = (bookmarks ?? []).filter { !$0.isBookmarklet }
        self.history = (history ?? []).filter { !$0.isBookmarklet }
        isHistorySynced = history != nil
        referenceDate = now
        stage = .searching
        rebuildIndex()
        applyQuery(preserving: nil)
    }

    public mutating func failLoading(_ message: String) {
        guard stage == .loadingBookmarks else { return }
        loadError = message
        stage = .searching
        rebuildIndex()
        applyQuery(preserving: nil)
    }

    /// Bookmarks and history in one list, a page in both once as a bookmark
    private mutating func rebuildIndex() {
        indexedPages = BrowserSearchRanking.index(BrowserSearchRanking.merge(
            bookmarks: bookmarks,
            history: history
        ))
    }

    public mutating func updateQuery(_ query: String) {
        guard isSearching else { return }
        self.query = query
        if stage == .searching {
            applyQuery(preserving: nil)
        }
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
    /// synced list with no bookmarks, or no bookmark matching the query
    public var emptyMessage: String? {
        guard stage == .searching, filteredBookmarks.isEmpty else {
            return nil
        }
        // The search text is in the input position, so it is not repeated.
        // Without synced history, the messages are the bookmarks' as before
        guard isHistorySynced else {
            if let loadError { return loadError }
            return bookmarks.isEmpty ? Self.syncedButEmptyMessage : Self.noMatchMessage
        }
        return bookmarks.isEmpty && history.isEmpty
            ? Self.pagesSyncedButEmptyMessage
            : Self.pagesNoMatchMessage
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

    public mutating func reset() {
        stage = .inactive
        query = ""
        composition = ""
        compositionConversions = []
        loadError = nil
        bookmarks = []
        history = []
        isHistorySynced = false
        indexedPages = []
        filteredBookmarks = []
        selectedBookmarkIndex = nil
    }

    private mutating func applyQuery(preserving bookmark: BrowserBookmark?) {
        // The typed text or any of its conversions after the query
        let searches = [searchText] + compositionConversions.map { query + $0 }
        filteredBookmarks = BrowserSearchRanking.rank(
            indexedPages,
            searches: searches,
            now: referenceDate
        )
        if let bookmark,
           let index = filteredBookmarks.firstIndex(of: bookmark) {
            selectedBookmarkIndex = index
        } else {
            selectedBookmarkIndex = filteredBookmarks.isEmpty ? nil : 0
        }
    }
}
