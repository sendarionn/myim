import Foundation
import Testing
@testable import MyIMECore

@Suite
struct SyncedBrowserHistoryStoreTests {
    private func temporaryStore() -> SyncedBrowserHistoryStore {
        SyncedBrowserHistoryStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("history-\(UUID().uuidString)", isDirectory: true))
    }

    private func entry(_ path: String, at time: Double, visits: Int = 1, title: String? = nil)
        -> HistorySyncMessage.Entry {
        .init(url: "https://example.com/\(path)", title: title ?? path,
              lastVisitTime: time, visitCount: visits)
    }

    private func replace(
        _ store: SyncedBrowserHistoryStore,
        profile: String = "p1",
        name: String = "Work",
        entries: [HistorySyncMessage.Entry],
        chunkSize: Int = 500
    ) throws -> Int {
        let syncID = UUID().uuidString
        let chunks = stride(from: 0, to: max(entries.count, 1), by: chunkSize).map {
            Array(entries[$0..<min($0 + chunkSize, entries.count)])
        }
        var count = 0
        for (index, chunk) in chunks.enumerated() {
            count = try store.apply(HistorySyncMessage(
                type: HistorySyncMessage.replaceType, profileID: profile, profileName: name,
                syncID: syncID, chunkIndex: index, isFinal: index == chunks.count - 1,
                entries: chunk
            ))
        }
        return count
    }

    private func pages(_ store: SyncedBrowserHistoryStore) -> [BrowserBookmark] {
        guard case let .synced(pages) = store.load() else { return [] }
        return pages
    }

    @Test
    func nothingIsSearchableBeforeTheFirstSync() {
        #expect(temporaryStore().load() == .notSynced)
    }

    /// Ten thousand pages arrive in chunks and are listed only once the
    /// last chunk is in
    @Test
    func aWholeListArrivesInChunks() throws {
        let store = temporaryStore()
        let entries = (0..<10_000).map { entry("\($0)", at: Double($0) * 1000) }
        let syncID = UUID().uuidString
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.replaceType, profileID: "p1", profileName: "Work",
            syncID: syncID, chunkIndex: 0, isFinal: false, entries: Array(entries[0..<500])
        ))
        #expect(store.load() == .notSynced)
        #expect(try replace(store, entries: entries) == 10_000)
        let listed = pages(store)
        #expect(listed.count == 10_000)
        #expect(listed.first?.url == "https://example.com/9999")
        #expect(listed.allSatisfy { !$0.isBookmarked && $0.profile == "Work" })
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        #expect(leftovers == ["p1.json"])
    }

    @Test
    func aChunkWithoutTheOnesBeforeItIsRefused() {
        let store = temporaryStore()
        #expect(throws: SyncedBrowserHistoryStore.StoreError.missingChunk) {
            try store.apply(HistorySyncMessage(
                type: HistorySyncMessage.replaceType, profileID: "p1",
                syncID: "s1", chunkIndex: 1, isFinal: true, entries: []
            ))
        }
    }

    /// A page visited again is kept once, with the later visit, Chrome's
    /// count and title
    @Test
    func visitsUpdateOnePagePerAddress() throws {
        let store = temporaryStore()
        _ = try replace(store, entries: [entry("a", at: 1000, visits: 2), entry("b", at: 2000)])
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.upsertType, profileID: "p1", profileName: "Work",
            entries: [entry("a", at: 5000, visits: 3, title: "A new"), entry("c", at: 4000)]
        ))
        let listed = pages(store)
        #expect(listed.map(\.url) == ["a", "c", "b"].map { "https://example.com/\($0)" })
        #expect(listed[0].title == "A new")
        #expect(listed[0].visitCount == 3)
        #expect(listed[0].lastVisitDate == Date(timeIntervalSince1970: 5))
    }

    @Test
    func removalsAndClearingAllOfTheHistoryAreReflected() throws {
        let store = temporaryStore()
        _ = try replace(store, entries: [entry("a", at: 1000), entry("b", at: 2000)])
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.removeType, profileID: "p1",
            urls: ["https://example.com/a"]
        ))
        #expect(pages(store).map(\.url) == ["https://example.com/b"])
        // Chrome's whole history cleared: an empty list stays synced
        #expect(try replace(store, entries: []) == 0)
        #expect(store.load() == .synced([]))
    }

    /// Turning the sync off deletes what was synced, chunks included
    @Test
    func clearingDeletesTheProfilesFiles() throws {
        let store = temporaryStore()
        _ = try replace(store, entries: [entry("a", at: 1000)])
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.replaceType, profileID: "p1",
            syncID: "s2", chunkIndex: 0, isFinal: false, entries: [entry("b", at: 1)]
        ))
        try store.apply(HistorySyncMessage(type: HistorySyncMessage.clearType, profileID: "p1"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
        #expect(store.load() == .notSynced)
    }

    @Test
    func profilesAreKeptApart() throws {
        let store = temporaryStore()
        _ = try replace(store, profile: "p1", name: "Work", entries: [entry("a", at: 1000)])
        _ = try replace(store, profile: "p2", name: "Home", entries: [entry("b", at: 2000)])
        try store.apply(HistorySyncMessage(type: HistorySyncMessage.clearType, profileID: "p2"))
        #expect(pages(store).map(\.profile) == ["Work"])
    }

    @Test
    func refusesPathsAsProfilesAndPagesThatAreNotWebAddresses() throws {
        let store = temporaryStore()
        #expect(throws: SyncedBrowserHistoryStore.StoreError.invalidProfileID) {
            try store.apply(HistorySyncMessage(
                type: HistorySyncMessage.upsertType, profileID: "../x", entries: []
            ))
        }
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.upsertType, profileID: "p1",
            entries: [
                .init(url: "chrome://settings", title: "", lastVisitTime: 1, visitCount: 1),
                .init(url: "javascript:alert(1)", title: "", lastVisitTime: 1, visitCount: 1),
                .init(url: "https://example.com/" + String(repeating: "a", count: 5000),
                      title: "", lastVisitTime: 1, visitCount: 1),
                entry("ok", at: 1)
            ]
        ))
        #expect(pages(store).map(\.url) == ["https://example.com/ok"])
    }

    @Test
    func keepsTheNewestPagesUpToTheLimit() throws {
        let store = temporaryStore()
        _ = try replace(store, entries: (0..<10_000).map { entry("\($0)", at: Double($0)) })
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.upsertType, profileID: "p1",
            entries: [entry("new", at: 1_000_000)]
        ))
        let listed = pages(store)
        #expect(listed.count == 10_000)
        #expect(listed.first?.url == "https://example.com/new")
        #expect(!listed.contains { $0.url == "https://example.com/0" })
    }
}

@Suite
struct BrowserHistorySearchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func bookmark(_ title: String, _ url: String) -> BrowserBookmark {
        BrowserBookmark(title: title, url: url, folderPath: "Bar", profile: "Chrome")
    }

    private func visited(_ title: String, _ url: String, daysAgo: Double, visits: Int = 1)
        -> BrowserBookmark {
        BrowserBookmark(title: title, url: url, folderPath: "", profile: "Chrome",
                        isBookmarked: false,
                        lastVisitDate: now.addingTimeInterval(-daysAgo * 86_400),
                        visitCount: visits)
    }

    private func session(
        bookmarks: [BrowserBookmark]?,
        history: [BrowserBookmark]?
    ) -> BookmarkSearchSession {
        var session = BookmarkSearchSession()
        session.begin()
        session.replaceContents(bookmarks: bookmarks, history: history, now: now)
        return session
    }

    /// All lists both, with a bookmarked page once; ⌥B moves to bookmarks
    /// and history alone and keeps the search text
    @Test
    func scopesListBookmarksHistoryOrBoth() {
        var search = session(
            bookmarks: [bookmark("myim", "https://github.com/sendarionn/myim")],
            history: [
                visited("myim repo", "https://github.com/sendarionn/myim", daysAgo: 1),
                visited("GitHub", "https://github.com/", daysAgo: 2)
            ]
        )
        // Without search text, bookmarks come first
        #expect(search.scope == .all)
        #expect(search.filteredBookmarks.map(\.url) == [
            "https://github.com/sendarionn/myim", "https://github.com/"
        ])
        #expect(search.filteredBookmarks[0].isBookmarked)
        // The bookmark carries its page's last visit
        #expect(search.filteredBookmarks[0].lastVisitDate != nil)

        search.updateQuery("github")
        search.cycleScope()
        #expect(search.scope == .bookmarks)
        #expect(search.query == "github")
        #expect(search.filteredBookmarks.map(\.url) == ["https://github.com/sendarionn/myim"])

        search.cycleScope()
        #expect(search.scope == .history)
        #expect(search.filteredBookmarks.allSatisfy { !$0.isBookmarked })
        #expect(search.filteredBookmarks.count == 2)

        search.cycleScope()
        #expect(search.scope == .all)
    }

    @Test
    func findsPagesByTitleAddressAndHost() {
        let pages = [
            visited("設定の画面", "https://example.com/settings", daysAgo: 1),
            visited("Docs", "https://developer.apple.com/documentation", daysAgo: 1)
        ]
        var search = session(bookmarks: [], history: pages)
        for (query, url) in [
            ("設定", "https://example.com/settings"),
            ("documentation", "https://developer.apple.com/documentation"),
            ("apple.com", "https://developer.apple.com/documentation")
        ] {
            search.updateQuery(query)
            #expect(search.filteredBookmarks.map(\.url) == [url])
        }
    }

    /// Title matches come first, bookmarks before history at the same match,
    /// and a page visited lately before one visited often long ago
    @Test
    func ordersByMatchThenBookmarkThenRecentVisits() {
        var search = session(
            bookmarks: [bookmark("Swift Forums", "https://forums.swift.org")],
            history: [
                visited("Old favourite about swift", "https://old.example/swift", daysAgo: 80, visits: 500),
                visited("Recent page about swift", "https://new.example/swift", daysAgo: 1, visits: 2),
                visited("Swift", "https://swift.org", daysAgo: 30),
                visited("Elsewhere", "https://elsewhere.example/swift-notes", daysAgo: 0)
            ]
        )
        search.updateQuery("swift")
        #expect(search.filteredBookmarks.map(\.url) == [
            "https://swift.org",
            "https://forums.swift.org",
            "https://new.example/swift",
            "https://old.example/swift",
            "https://elsewhere.example/swift-notes"
        ])
    }

    @Test
    func rowsShowTheHostAndTheLastVisit() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let today = visited("myim", "https://www.github.com/sendarionn/myim", daysAgo: 0)
        #expect(BrowserSearchRanking.rowText(today, now: now, calendar: calendar)
            .hasPrefix("myim — github.com · "))
        let older = visited("Old", "https://example.com", daysAgo: 400)
        #expect(BrowserSearchRanking.rowText(older, now: now, calendar: calendar)
            == "Old — example.com · 2025/12/11")
        #expect(BrowserSearchRanking.rowText(bookmark("", "https://a.example"), now: now)
            == "https://a.example")
    }

    @Test
    func explainsEmptyListsForEachScope() {
        var search = session(bookmarks: nil, history: nil)
        #expect(search.emptyMessage == BookmarkSearchSession.notSyncedMessage)
        search.cycleScope()
        search.cycleScope()
        #expect(search.emptyMessage == BookmarkSearchSession.historyNotSyncedMessage)

        var synced = session(bookmarks: [], history: [visited("a", "https://a.example", daysAgo: 1)])
        synced.updateQuery("zzz")
        #expect(synced.emptyMessage == BookmarkSearchSession.pagesNoMatchMessage)
        synced.cycleScope()
        #expect(synced.emptyMessage == BookmarkSearchSession.syncedButEmptyMessage)
    }
}
