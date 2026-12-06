import Darwin
import Foundation

/// What the synced files of a search are now: each file's name, size,
/// modification time and file number. A sync replaces a file atomically,
/// so a new file number shows it even within the same second; a removed
/// file or directory drops out of it
public struct SyncedFilesSignature: Equatable, Sendable {
    struct Stamp: Equatable, Sendable {
        let name: String
        let size: Int64
        let modified: Int64
        let fileNumber: UInt64
    }

    let stamps: [Stamp]

    static func of(_ directories: [(tag: String, files: [URL])]) -> Self {
        var stamps: [Stamp] = []
        for (tag, files) in directories {
            for file in files {
                var info = stat()
                guard stat(file.path, &info) == 0 else { continue }
                stamps.append(Stamp(
                    name: tag + "/" + file.lastPathComponent,
                    size: Int64(info.st_size),
                    modified: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000
                        + Int64(info.st_mtimespec.tv_nsec),
                    fileNumber: UInt64(info.st_ino)
                ))
            }
        }
        return Self(stamps: stamps.sorted { $0.name < $1.name })
    }
}

/// The synced bookmarks and history merged and folded for searching,
/// built once for a version of the synced files and shared by every
/// search until the files change. It never changes once built
public final class BrowserSearchIndex: @unchecked Sendable {
    /// Tells one index from another; a later one has a larger number
    public let generation: UInt64
    let signature: SyncedFilesSignature?
    /// Why nothing could be read, such as nothing synced yet
    public let loadError: String?
    public let isHistorySynced: Bool
    public let bookmarkCount: Int
    public let historyCount: Int
    public let pages: [BrowserSearchRanking.Indexed]

    private let lock = NSLock()
    private var recencyCache: (date: Date, values: [Double])?

    /// Both lists as synced; nil for one the extension has not synced.
    /// Bookmarklets are left out
    public convenience init(
        bookmarks: [BrowserBookmark]?,
        history: [BrowserBookmark]?
    ) {
        self.init(bookmarks: bookmarks, history: history, signature: nil)
    }

    init(
        bookmarks: [BrowserBookmark]?,
        history: [BrowserBookmark]?,
        signature: SyncedFilesSignature?,
        loadError: String? = nil
    ) {
        let bookmarkList = (bookmarks ?? []).filter { !$0.isBookmarklet }
        let historyList = (history ?? []).filter { !$0.isBookmarklet }
        generation = Self.nextGeneration()
        self.signature = signature
        self.loadError = loadError
            ?? (bookmarks == nil ? BookmarkSearchSession.notSyncedMessage : nil)
        isHistorySynced = history != nil
        bookmarkCount = bookmarkList.count
        historyCount = historyList.count
        pages = BrowserSearchRanking.index(BrowserSearchRanking.merge(
            bookmarks: bookmarkList,
            history: historyList
        ))
    }

    /// Nothing to search, with the reason
    public static func failed(_ message: String) -> BrowserSearchIndex {
        BrowserSearchIndex(bookmarks: [], history: nil, signature: nil, loadError: message)
    }

    /// Every page's recency from the date a search measures from; counted
    /// once for the date and kept while searches use it
    public func recencies(from date: Date) -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        if let recencyCache, recencyCache.date == date {
            return recencyCache.values
        }
        let values = BrowserSearchRanking.recencies(pages, now: date)
        recencyCache = (date, values)
        return values
    }

    private static let generationLock = NSLock()
    nonisolated(unsafe) private static var lastGeneration: UInt64 = 0

    private static func nextGeneration() -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        lastGeneration += 1
        return lastGeneration
    }
}

/// Keeps the search index of one browser's synced data for the process,
/// so opening the search again does not read and fold the files again.
/// The files are checked each time the index is asked for, and the index
/// is rebuilt only when they were added, changed or removed
public final class BrowserSearchIndexStore: @unchecked Sendable {
    public static let shared = BrowserSearchIndexStore(
        bookmarkDirectory: SyncedBookmarkStore.defaultDirectory,
        historyDirectory: SyncedBrowserHistoryStore.defaultDirectory,
        browser: .chrome
    )

    public let bookmarkDirectory: URL?
    public let historyDirectory: URL?
    public let browser: SyncedBrowser

    private let lock = NSLock()
    private let buildLock = NSLock()
    private var cached: BrowserSearchIndex?
    private var buildCount = 0

    public init(bookmarkDirectory: URL?, historyDirectory: URL?, browser: SyncedBrowser) {
        self.bookmarkDirectory = bookmarkDirectory
        self.historyDirectory = historyDirectory
        self.browser = browser
    }

    /// The synced files as they are now, cheap enough to check on any key
    public func signature() -> SyncedFilesSignature {
        SyncedFilesSignature.of([
            ("bookmarks", bookmarkDirectory.flatMap {
                SyncedBrowser.profileFiles(in: $0, of: browser)
            } ?? []),
            ("history", historyDirectory.flatMap {
                SyncedBrowser.profileFiles(in: $0, of: browser)
            } ?? [])
        ])
    }

    /// Whether the index still shows the synced files as they are
    public func isCurrent(_ index: BrowserSearchIndex) -> Bool {
        index.signature != nil && index.signature == signature()
    }

    /// How many times the files were read, for tests
    var builds: Int {
        lock.lock()
        defer { lock.unlock() }
        return buildCount
    }

    /// The index of the synced files as they are now, built when they
    /// changed. It reads files, so it is called off the main thread; two
    /// callers at once build it once
    public func currentIndex() -> BrowserSearchIndex {
        buildLock.lock()
        defer { buildLock.unlock() }
        var signature = signature()
        lock.lock()
        let cached = cached
        lock.unlock()
        if let cached, cached.signature == signature {
            return cached
        }
        var index = build(signature: signature)
        // Files that changed while they were read are read again, so the
        // index never mixes two versions under one signature
        for _ in 0..<2 {
            let after = self.signature()
            guard after != signature else { break }
            signature = after
            index = build(signature: signature)
        }
        lock.lock()
        self.cached = index
        buildCount += 1
        lock.unlock()
        return index
    }

    private func build(signature: SyncedFilesSignature) -> BrowserSearchIndex {
        let bookmarks: [BrowserBookmark]? = switch bookmarkDirectory.map({
            SyncedBookmarkStore(directory: $0).load(browser: browser)
        }) ?? .notSynced {
        case .notSynced: nil
        case let .synced(bookmarks): bookmarks
        }
        let history: [BrowserBookmark]? = switch historyDirectory.map({
            SyncedBrowserHistoryStore(directory: $0).load(browser: browser)
        }) ?? .notSynced {
        case .notSynced: nil
        case let .synced(pages): pages
        }
        return BrowserSearchIndex(bookmarks: bookmarks, history: history, signature: signature)
    }
}

/// Tells work running on another thread that it is no longer wanted;
/// a task's cancellation does not reach a detached task by itself
public final class SearchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
