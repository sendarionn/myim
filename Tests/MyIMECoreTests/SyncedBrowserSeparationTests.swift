import Foundation
import Testing
@testable import MyIMECore

/// Only Chrome is synced: messages from another browser are refused, and
/// files Firefox synced before its support was removed are never read
@Suite
struct SyncedBrowserSeparationTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("browsers-\(UUID().uuidString)", isDirectory: true)
    }

    private func bookmarks(_ browser: String?, _ profileID: String, _ name: String, _ titles: [String])
        -> BookmarkSyncMessage {
        BookmarkSyncMessage(
            browser: browser,
            profileID: profileID,
            profileName: name,
            bookmarks: titles.map {
                .init(title: $0, url: "https://example.com/\($0)", folderPath: "")
            }
        )
    }

    private func listed(_ store: SyncedBookmarkStore) -> [BrowserBookmark] {
        guard case let .synced(bookmarks) = store.load() else { return [] }
        return bookmarks
    }

    private let legacyFirefoxFile = """
    {"version":1,"profileID":"p1","profileName":"Default","syncedAt":"2026-11-01T00:00:00Z",
     "bookmarks":[{"title":"firefox","url":"https://example.com/firefox","folderPath":""}]}
    """

    /// Data Chrome synced before a browser was sent, and messages without
    /// a browser, are Chrome's
    @Test
    func earlierChromeDataIsStillRead() throws {
        let store = SyncedBookmarkStore(directory: directory())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let earlier = """
        {"version":1,"profileID":"old","profileName":"Work","syncedAt":"2026-11-01T00:00:00Z",
         "bookmarks":[{"title":"old","url":"https://example.com/old","folderPath":""}]}
        """
        try Data(earlier.utf8).write(to: store.directory.appendingPathComponent("old.json"))
        try store.replace(with: bookmarks(nil, "p2", "Home", ["new"]))

        #expect(listed(store).map { "\($0.browser):\($0.title)" } == ["Chrome:new", "Chrome:old"])
        #expect(FileManager.default.fileExists(
            atPath: store.directory.appendingPathComponent("p2.json").path))
    }

    @Test(arguments: ["firefox", "safari"])
    func anotherBrowsersBookmarksAreRefused(_ browser: String) throws {
        let store = SyncedBookmarkStore(directory: directory())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(throws: SyncedBookmarkStore.StoreError.invalidMessage) {
            try store.replace(with: bookmarks(browser, "p1", "Default", ["a"]))
        }
        #expect(!FileManager.default.fileExists(
            atPath: store.directory.appendingPathComponent("firefox-p1.json").path))
    }

    @Test
    func firefoxHistoryIsRefusedAndChromesIsKept() throws {
        let store = SyncedBrowserHistoryStore(directory: directory())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.replaceType, browser: "chrome", profileID: "p1",
            profileName: "Default", syncID: "s1", chunkIndex: 0, isFinal: true,
            entries: [.init(url: "https://example.com/chrome", title: "chrome",
                            lastVisitTime: 1000, visitCount: 1)]
        ))
        for message in [
            HistorySyncMessage(
                type: HistorySyncMessage.replaceType, browser: "firefox", profileID: "p1",
                profileName: "Default", syncID: "s1", chunkIndex: 0, isFinal: true,
                entries: [.init(url: "https://example.com/firefox", title: "firefox",
                                lastVisitTime: 1000, visitCount: 1)]
            ),
            HistorySyncMessage(
                type: HistorySyncMessage.removeType, browser: "firefox", profileID: "p1",
                urls: ["https://example.com/chrome"]
            ),
            HistorySyncMessage(type: HistorySyncMessage.clearType, browser: "firefox", profileID: "p1")
        ] {
            #expect(throws: (any Error).self) { try store.apply(message) }
        }
        guard case let .synced(pages) = store.load() else {
            Issue.record("Chrome's history was removed")
            return
        }
        #expect(pages.map(\.url) == ["https://example.com/chrome"])
        #expect(pages.map(\.browser) == ["Chrome"])
    }

    /// A file Firefox synced earlier is left out even when every browser
    /// is loaded
    @Test
    func earlierFirefoxFilesAreNotRead() throws {
        let bookmarkStore = SyncedBookmarkStore(directory: directory())
        let historyStore = SyncedBrowserHistoryStore(directory: directory())
        defer {
            try? FileManager.default.removeItem(at: bookmarkStore.directory)
            try? FileManager.default.removeItem(at: historyStore.directory)
        }
        try bookmarkStore.replace(with: bookmarks("chrome", "p1", "Default", ["chrome"]))
        try Data(legacyFirefoxFile.utf8).write(
            to: bookmarkStore.directory.appendingPathComponent("firefox-p1.json"))

        #expect(listed(bookmarkStore).map(\.title) == ["chrome"])
        guard case let .synced(chrome) = bookmarkStore.load(browser: .chrome) else {
            Issue.record("not synced")
            return
        }
        #expect(chrome.map(\.title) == ["chrome"])

        // Only a Firefox file is the same as nothing synced
        try FileManager.default.createDirectory(at: historyStore.directory, withIntermediateDirectories: true)
        let history = """
        {"version":1,"profileID":"p1","profileName":"Default","syncedAt":"2026-11-01T00:00:00Z",
         "entries":[{"url":"https://example.com/firefox","title":"firefox","lastVisitTime":1000,"visitCount":1}]}
        """
        try Data(history.utf8).write(
            to: historyStore.directory.appendingPathComponent("firefox-p1.json"))
        if case .synced = historyStore.load() {
            Issue.record("Firefox's history was read")
        }
    }

    @Test
    func firefoxIsNoLongerABrowser() {
        #expect(SyncedBrowser(messageValue: "firefox") == nil)
        #expect(SyncedBrowser(messageValue: nil) == .chrome)
        #expect(SyncedBrowser(fileStem: "firefox-p1") == nil)
        #expect(SyncedBrowser(fileStem: "p1") == .chrome)
        #expect(SyncedBrowser.allCases == [.chrome])
    }

    /// A page in two profiles is one row, as a bookmark when either has it
    @Test
    func aPageInTwoProfilesIsListedOnce() {
        var search = BookmarkSearchSession()
        search.begin()
        search.replaceContents(
            bookmarks: [
                BrowserBookmark(title: "Swift", url: "https://swift.org", folderPath: "",
                                profile: "Default", browser: "Chrome"),
                BrowserBookmark(title: "Swift.org", url: "https://swift.org", folderPath: "Bar",
                                profile: "Work", browser: "Chrome")
            ],
            history: [
                BrowserBookmark(title: "Swift", url: "https://swift.org", folderPath: "",
                                profile: "Work", isBookmarked: false,
                                lastVisitDate: Date(), visitCount: 2, browser: "Chrome")
            ]
        )
        #expect(search.filteredBookmarks.count == 1)
        #expect(search.filteredBookmarks.first?.isBookmarked == true)
    }
}
