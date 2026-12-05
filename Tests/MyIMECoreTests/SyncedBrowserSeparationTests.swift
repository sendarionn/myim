import Foundation
import Testing
@testable import MyIMECore

/// Chrome's and Firefox's profiles are kept apart, so one browser's sync
/// or removal never touches the other's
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

    @Test
    func profilesOfTheSameNameAndIDInTwoBrowsersAreKeptApart() throws {
        let store = SyncedBookmarkStore(directory: directory())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.replace(with: bookmarks("chrome", "p1", "Default", ["a"]))
        try store.replace(with: bookmarks("firefox", "p1", "Default", ["b"]))

        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: store.directory.path))
            == ["p1.json", "firefox-p1.json"])
        #expect(listed(store).map { "\($0.browser):\($0.title)" } == ["Chrome:a", "Firefox:b"])

        // Firefox syncing again replaces only Firefox's
        try store.replace(with: bookmarks("firefox", "p1", "Default", []))
        #expect(listed(store).map(\.title) == ["a"])
    }

    /// Data Chrome synced before Firefox was supported, and messages without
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

    @Test
    func anUnknownBrowserIsRefused() {
        let store = SyncedBookmarkStore(directory: directory())
        #expect(throws: SyncedBookmarkStore.StoreError.invalidMessage) {
            try store.replace(with: bookmarks("safari", "p1", "Default", ["a"]))
        }
    }

    @Test
    func clearingFirefoxHistoryLeavesChromes() throws {
        let store = SyncedBrowserHistoryStore(directory: directory())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        for browser in ["chrome", "firefox"] {
            try store.apply(HistorySyncMessage(
                type: HistorySyncMessage.replaceType, browser: browser, profileID: "p1",
                profileName: "Default", syncID: "s1", chunkIndex: 0, isFinal: true,
                entries: [.init(url: "https://example.com/\(browser)", title: browser,
                                lastVisitTime: 1000, visitCount: 1)]
            ))
        }
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.removeType, browser: "firefox", profileID: "p1",
            urls: ["https://example.com/chrome"]
        ))
        try store.apply(HistorySyncMessage(
            type: HistorySyncMessage.clearType, browser: "firefox", profileID: "p1"
        ))
        guard case let .synced(pages) = store.load() else {
            Issue.record("Chrome's history was removed")
            return
        }
        #expect(pages.map(\.url) == ["https://example.com/chrome"])
        #expect(pages.map(\.browser) == ["Chrome"])
    }

    /// A page in both browsers is one row, as a bookmark when either has it
    @Test
    func aPageInBothBrowsersIsListedOnce() {
        var search = BookmarkSearchSession()
        search.begin()
        search.replaceContents(
            bookmarks: [
                BrowserBookmark(title: "Swift", url: "https://swift.org", folderPath: "",
                                profile: "Default", browser: "Chrome"),
                BrowserBookmark(title: "Swift.org", url: "https://swift.org", folderPath: "Bar",
                                profile: "Default", browser: "Firefox")
            ],
            history: [
                BrowserBookmark(title: "Swift", url: "https://swift.org", folderPath: "",
                                profile: "Default", isBookmarked: false,
                                lastVisitDate: Date(), visitCount: 2, browser: "Firefox")
            ]
        )
        #expect(search.filteredBookmarks.count == 1)
        #expect(search.filteredBookmarks.first?.isBookmarked == true)
    }
}
