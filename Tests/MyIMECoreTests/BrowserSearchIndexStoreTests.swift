import Foundation
import Testing
@testable import MyIMECore

/// The ⌥B search reads only Chrome's synced data, keeps its index for the
/// process while the files are unchanged, and never lists what a sync or
/// a removal took away
@Suite
struct BrowserSearchIndexStoreTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("search-index-\(UUID().uuidString)", isDirectory: true)
    private var bookmarkStore: SyncedBookmarkStore {
        SyncedBookmarkStore(directory: root.appendingPathComponent("bookmarks"))
    }
    private var historyStore: SyncedBrowserHistoryStore {
        SyncedBrowserHistoryStore(directory: root.appendingPathComponent("history"))
    }
    private var store: BrowserSearchIndexStore {
        BrowserSearchIndexStore(
            bookmarkDirectory: bookmarkStore.directory,
            historyDirectory: historyStore.directory,
            browser: .chrome
        )
    }

    private func syncBookmarks(_ browser: String?, _ titles: [String], profile: String = "p1") throws {
        try bookmarkStore.replace(with: BookmarkSyncMessage(
            browser: browser, profileID: profile, profileName: "Default",
            bookmarks: titles.map {
                .init(title: $0, url: "https://\(browser ?? "chrome").example.com/\($0)", folderPath: "")
            }
        ))
    }

    private func syncHistory(_ browser: String, _ titles: [String]) throws {
        try historyStore.apply(HistorySyncMessage(
            type: HistorySyncMessage.replaceType, browser: browser, profileID: "p1",
            profileName: "Default", syncID: "s1", chunkIndex: 0, isFinal: true,
            entries: titles.enumerated().map {
                .init(url: "https://\(browser).example.com/h/\($1)", title: $1,
                      lastVisitTime: 1_000_000 + Double($0), visitCount: 1)
            }
        ))
    }

    private func found(_ store: BrowserSearchIndexStore, _ text: String = "") -> [String] {
        var session = BookmarkSearchSession()
        session.begin(now: Date(timeIntervalSince1970: 2_000))
        session.replaceIndex(store.currentIndex())
        session.updateQuery(text)
        session.searchNow()
        return session.filteredBookmarks.map(\.title)
    }

    /// Writes a file under the name Firefox's sync used before its support
    /// was removed
    private func writeLegacyFirefox(_ titles: [String]) throws {
        let bookmarks = titles.map {
            #"{"title":"\#($0)","url":"https://firefox.example.com/\#($0)","folderPath":""}"#
        }.joined(separator: ",")
        try FileManager.default.createDirectory(at: bookmarkStore.directory, withIntermediateDirectories: true)
        try Data(#"{"version":1,"profileID":"p1","profileName":"Default","syncedAt":"2026-11-01T00:00:00Z","bookmarks":[\#(bookmarks)]}"#.utf8)
            .write(to: bookmarkStore.directory.appendingPathComponent("firefox-p1.json"))
        let entries = titles.enumerated().map {
            #"{"url":"https://firefox.example.com/h/\#($1)","title":"\#($1)","lastVisitTime":\#(1_000_000 + $0),"visitCount":1}"#
        }.joined(separator: ",")
        try FileManager.default.createDirectory(at: historyStore.directory, withIntermediateDirectories: true)
        try Data(#"{"version":1,"profileID":"p1","profileName":"Default","syncedAt":"2026-11-01T00:00:00Z","entries":[\#(entries)]}"#.utf8)
            .write(to: historyStore.directory.appendingPathComponent("firefox-p1.json"))
    }

    // MARK: Chrome only

    @Test
    func earlierFirefoxFilesAreNotSearched() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try syncBookmarks("chrome", ["chrome-bookmark"])
        try syncHistory("chrome", ["chrome-page"])
        try writeLegacyFirefox(["firefox-bookmark"])

        #expect(found(store) == ["chrome-bookmark", "chrome-page"])
        guard case let .synced(all) = bookmarkStore.load() else {
            Issue.record("not synced")
            return
        }
        #expect(all.map(\.title) == ["chrome-bookmark"])
    }

    /// Data Chrome synced before a browser was sent has no browser in it
    @Test
    func earlierChromeDataIsStillSearched() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: bookmarkStore.directory, withIntermediateDirectories: true)
        let earlier = """
        {"version":1,"profileID":"old","profileName":"Work","syncedAt":"2026-11-01T00:00:00Z",
         "bookmarks":[{"title":"old","url":"https://example.com/old","folderPath":""}]}
        """
        try Data(earlier.utf8).write(to: bookmarkStore.directory.appendingPathComponent("old.json"))
        try syncBookmarks(nil, ["new"], profile: "p2")

        #expect(Set(found(store)) == ["old", "new"])
    }

    @Test
    func onlyEarlierFirefoxFilesAreNotSyncedForTheSearch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try writeLegacyFirefox(["f"])
        let index = store.currentIndex()
        #expect(index.loadError == BookmarkSearchSession.notSyncedMessage)
        #expect(index.pages.isEmpty)
    }

    // MARK: Reuse and changes

    @Test
    func theIndexIsReusedWhileTheFilesAreUnchanged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try syncBookmarks("chrome", ["a"])
        let store = store
        let first = store.currentIndex()
        let second = store.currentIndex()

        #expect(first === second)
        #expect(store.builds == 1)
        #expect(store.isCurrent(first))
    }

    @Test
    func aSyncIsSearchedAndItsRemovalsAreGone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = store
        try syncBookmarks("chrome", ["a", "b"])
        try syncHistory("chrome", ["visited"])
        #expect(Set(found(store)) == ["a", "b", "visited"])
        let before = store.currentIndex()

        // A bookmark removed in Chrome, and the history deleted
        try syncBookmarks("chrome", ["a"])
        try historyStore.apply(HistorySyncMessage(
            type: HistorySyncMessage.clearType, browser: "chrome", profileID: "p1"
        ))

        #expect(!store.isCurrent(before))
        #expect(found(store) == ["a"])
        #expect(store.currentIndex().generation > before.generation)
    }

    @Test
    func removingTheSyncedDirectoriesEmptiesTheSearch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = store
        try syncBookmarks("chrome", ["a"])
        #expect(found(store) == ["a"])

        try FileManager.default.removeItem(at: root)

        #expect(found(store).isEmpty)
        #expect(store.currentIndex().loadError == BookmarkSearchSession.notSyncedMessage)
    }

    /// A whole-history sync still in progress is not searched and does not
    /// make the index be built again
    @Test
    func aSyncInProgressIsNotSearched() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = store
        try syncHistory("chrome", ["done"])
        _ = store.currentIndex()
        try historyStore.apply(HistorySyncMessage(
            type: HistorySyncMessage.replaceType, browser: "chrome", profileID: "p1",
            profileName: "Default", syncID: "s2", chunkIndex: 0, isFinal: false,
            entries: [.init(url: "https://chrome.example.com/h/partial", title: "partial",
                            lastVisitTime: 2_000_000, visitCount: 1)]
        ))

        #expect(found(store) == ["done"])
        #expect(store.builds == 1)
    }

    // MARK: Same results as before

    /// With Firefox's earlier files beside it, the list is what Chrome's
    /// data alone gives, in the same order
    @Test
    func chromesResultsAreTheSameWithEarlierFirefoxFilesBeside() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let titles = (0..<60).map { "page \($0) \(["swift", "構造", "設計"][$0 % 3])" }
        try syncBookmarks("chrome", Array(titles.prefix(20)))
        try syncHistory("chrome", titles)
        guard case let .synced(bookmarks) = bookmarkStore.load(),
              case let .synced(history) = historyStore.load() else {
            Issue.record("not synced")
            return
        }
        let now = Date(timeIntervalSince1970: 2_000)
        var chromeOnly = BookmarkSearchSession()
        chromeOnly.begin(now: now)
        chromeOnly.replaceContents(bookmarks: bookmarks, history: history)

        try writeLegacyFirefox(Array(titles.suffix(30)))
        var shared = BookmarkSearchSession()
        shared.begin(now: now)
        shared.replaceIndex(store.currentIndex())

        for text in ["", "swift", "構造", "page 1", "example"] {
            chromeOnly.updateQuery(text)
            chromeOnly.searchNow()
            shared.updateQuery(text)
            shared.searchNow()
            #expect(shared.filteredBookmarks == chromeOnly.filteredBookmarks)
        }
    }
}
