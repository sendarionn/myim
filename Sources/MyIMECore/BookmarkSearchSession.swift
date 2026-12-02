import Foundation

public struct BookmarkSearchSession: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case inactive
        case loadingBookmarks
        case searching
        case loadingFormats
        case selectingFormat
    }

    public private(set) var stage: Stage = .inactive
    public private(set) var query = ""
    public private(set) var loadError: String?
    public private(set) var bookmarks: [BrowserBookmark] = []
    /// Pages from the synced browsing history, newest visit first
    public private(set) var history: [BrowserBookmark] = []
    /// Whether the extension has synced any history at all
    public private(set) var isHistorySynced = false
    public private(set) var scope: BrowserSearchScope = .all
    /// What recency is measured from, fixed while the list is open
    public private(set) var referenceDate = Date()
    private var indexedPages: [BrowserSearchRanking.Indexed] = []
    /// The pages found, bookmarks and history alike; the name is kept from
    /// when only bookmarks were searched
    public private(set) var filteredBookmarks: [BrowserBookmark] = []
    public private(set) var selectedBookmarkIndex: Int?
    public private(set) var formatBookmark: BrowserBookmark?
    public private(set) var formats: [BookmarkFormatCandidate] = []
    public private(set) var selectedFormatIndex: Int?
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
    public var isSelectingFormat: Bool {
        stage == .loadingFormats || stage == .selectingFormat
    }

    public var selectedBookmark: BrowserBookmark? {
        guard let selectedBookmarkIndex,
              filteredBookmarks.indices.contains(selectedBookmarkIndex) else {
            return nil
        }
        return filteredBookmarks[selectedBookmarkIndex]
    }

    public var selectedFormat: BookmarkFormatCandidate? {
        guard let selectedFormatIndex,
              formats.indices.contains(selectedFormatIndex) else { return nil }
        return formats[selectedFormatIndex]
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

    /// Moves to the next of all, bookmarks and history, keeping the search
    /// text and, when it is still listed, the selected page
    public mutating func cycleScope() {
        guard isSearching else { return }
        scope = scope.next
        rebuildIndex()
        if stage == .searching {
            applyQuery(preserving: selectedBookmark)
        }
    }

    private mutating func rebuildIndex() {
        indexedPages = BrowserSearchRanking.index(BrowserSearchRanking.merge(
            bookmarks: scope == .history ? [] : bookmarks,
            history: history,
            includesHistoryOnlyPages: scope != .bookmarks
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

    @discardableResult
    public mutating func beginFormatLoading() -> BrowserBookmark? {
        guard stage == .searching, let bookmark = selectedBookmark else {
            return nil
        }
        formatBookmark = bookmark
        formats = []
        selectedFormatIndex = nil
        stage = .loadingFormats
        return bookmark
    }

    public func acceptsFormats(for bookmark: BrowserBookmark) -> Bool {
        stage == .loadingFormats && formatBookmark == bookmark
    }

    public mutating func replaceFormats(_ formats: [BookmarkFormatCandidate]) {
        guard stage == .loadingFormats else { return }
        self.formats = formats
        selectedFormatIndex = formats.isEmpty ? nil : 0
        stage = .selectingFormat
    }

    public mutating func moveFormatSelection(by offset: Int) {
        guard stage == .selectingFormat else { return }
        selectedFormatIndex = LinearCandidateNavigator.index(
            from: selectedFormatIndex,
            offset: offset,
            candidateCount: formats.count
        )
    }

    public mutating func selectFormat(at index: Int?) {
        guard stage == .selectingFormat else { return }
        guard let index else {
            selectedFormatIndex = nil
            return
        }
        guard formats.indices.contains(index) else { return }
        selectedFormatIndex = index
    }

    public mutating func returnToSearch() {
        guard isSelectingFormat else { return }
        let previous = formatBookmark
        formatBookmark = nil
        formats = []
        selectedFormatIndex = nil
        stage = .searching
        applyQuery(preserving: previous)
    }

    /// Why no bookmark is listed: nothing synced from the extension yet, a
    /// synced list with no bookmarks, or no bookmark matching the query
    public var emptyMessage: String? {
        guard stage == .searching, filteredBookmarks.isEmpty else {
            return nil
        }
        // The search text is in the input position, so it is not repeated
        // Without synced history, all is the bookmarks as before
        switch scope == .all && !isHistorySynced ? .bookmarks : scope {
        case .bookmarks:
            if let loadError { return loadError }
            return bookmarks.isEmpty ? Self.syncedButEmptyMessage : Self.noMatchMessage
        case .history:
            guard isHistorySynced else { return Self.historyNotSyncedMessage }
            return history.isEmpty
                ? Self.historySyncedButEmptyMessage
                : Self.historyNoMatchMessage
        case .all:
            return bookmarks.isEmpty && history.isEmpty
                ? Self.pagesSyncedButEmptyMessage
                : Self.pagesNoMatchMessage
        }
    }

    public static let notSyncedMessage =
        "Chrome拡張機能からまだ同期されていません"
    public static let noMatchMessage = "一致するブックマークがありません"
    public static let syncedButEmptyMessage =
        "同期済みのブックマークが0件です"
    public static let historyNotSyncedMessage =
        "閲覧履歴はまだ同期されていません"
    public static let historyNoMatchMessage = "一致する閲覧履歴がありません"
    public static let historySyncedButEmptyMessage =
        "同期済みの閲覧履歴が0件です"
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

    public func formatPageRange(pageSize: Int) -> Range<Int> {
        LinearCandidateNavigator.pageRange(
            containing: selectedFormatIndex,
            pageSize: pageSize,
            candidateCount: formats.count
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
        scope = .all
        indexedPages = []
        filteredBookmarks = []
        selectedBookmarkIndex = nil
        formatBookmark = nil
        formats = []
        selectedFormatIndex = nil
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
