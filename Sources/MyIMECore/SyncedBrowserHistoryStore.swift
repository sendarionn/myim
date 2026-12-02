import Foundation

/// What the Chrome extension sends about one profile's browsing history.
/// A whole list comes in chunks of `replaceHistory`; visits and removals
/// after it come as `upsertHistory` and `removeHistory`, and
/// `clearHistory` deletes what was synced
public struct HistorySyncMessage: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let url: String
        public let title: String
        /// Milliseconds since 1970, as Chrome gives it
        public let lastVisitTime: Double
        public let visitCount: Int

        public init(url: String, title: String, lastVisitTime: Double, visitCount: Int) {
            self.url = url
            self.title = title
            self.lastVisitTime = lastVisitTime
            self.visitCount = visitCount
        }
    }

    public static let replaceType = "replaceHistory"
    public static let upsertType = "upsertHistory"
    public static let removeType = "removeHistory"
    public static let clearType = "clearHistory"
    public static let types: Set<String> = [replaceType, upsertType, removeType, clearType]

    public let type: String
    public let profileID: String
    public let profileName: String?
    /// One whole-list sync, the same in each of its chunks
    public let syncID: String?
    public let chunkIndex: Int?
    public let isFinal: Bool?
    public let entries: [Entry]?
    public let urls: [String]?

    public init(
        type: String,
        profileID: String,
        profileName: String? = nil,
        syncID: String? = nil,
        chunkIndex: Int? = nil,
        isFinal: Bool? = nil,
        entries: [Entry]? = nil,
        urls: [String]? = nil
    ) {
        self.type = type
        self.profileID = profileID
        self.profileName = profileName
        self.syncID = syncID
        self.chunkIndex = chunkIndex
        self.isFinal = isFinal
        self.entries = entries
        self.urls = urls
    }
}

/// The browsing history Chrome extensions have synced, one file per
/// profile apart from the bookmarks, searchable while Chrome is closed.
/// Each page is kept once with its last visit and Chrome's visit count
public struct SyncedBrowserHistoryStore: Sendable {
    public enum Contents: Equatable, Sendable {
        case notSynced
        case synced([BrowserBookmark])
    }

    public enum StoreError: Error, Equatable {
        case invalidMessage
        case invalidProfileID
        /// A chunk arrived without the ones before it
        case missingChunk
    }

    public static let maximumEntryCount = 10_000
    static let maximumURLLength = 4096
    static let maximumTitleLength = 1000

    struct ProfileFile: Codable {
        let version: Int
        let profileID: String
        let profileName: String
        let syncedAt: Date
        var entries: [HistorySyncMessage.Entry]
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var defaultDirectory: URL? {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first?
            .appendingPathComponent("myim", isDirectory: true)
            .appendingPathComponent("history", isDirectory: true)
    }

    /// Applies one message and returns how many pages the profile keeps
    @discardableResult
    public func apply(_ message: HistorySyncMessage, now: Date = Date()) throws -> Int {
        guard HistorySyncMessage.types.contains(message.type) else {
            throw StoreError.invalidMessage
        }
        guard SyncedBookmarkStore.isValidProfileID(message.profileID) else {
            throw StoreError.invalidProfileID
        }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let profileName = message.profileName ?? "Chrome"
        switch message.type {
        case HistorySyncMessage.replaceType:
            return try replace(with: message, profileName: profileName, now: now)
        case HistorySyncMessage.upsertType:
            var file = read(profileFile(message.profileID)) ?? ProfileFile(
                version: 1,
                profileID: message.profileID,
                profileName: profileName,
                syncedAt: now,
                entries: []
            )
            file.entries = Self.merged(file.entries, Self.valid(message.entries ?? []))
            return try write(file, profileName: profileName, now: now)
        case HistorySyncMessage.removeType:
            guard var file = read(profileFile(message.profileID)) else { return 0 }
            let removed = Set(message.urls ?? [])
            file.entries.removeAll { removed.contains($0.url) }
            return try write(file, profileName: profileName, now: now)
        default:
            try removeFiles(of: message.profileID, includingProfile: true)
            return 0
        }
    }

    /// Every synced profile's pages, newest visit first; the same page in
    /// several profiles is listed once, from its latest visit
    public func load() -> Contents {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return .notSynced
        }
        var latest: [String: BrowserBookmark] = [:]
        var foundProfile = false
        for file in files where file.pathExtension == "json"
            && SyncedBookmarkStore.isValidProfileID(file.deletingPathExtension().lastPathComponent) {
            guard let profile = read(file) else { continue }
            foundProfile = true
            for entry in profile.entries {
                let page = BrowserBookmark(
                    title: entry.title,
                    url: entry.url,
                    folderPath: "",
                    profile: profile.profileName,
                    isBookmarked: false,
                    lastVisitDate: Date(timeIntervalSince1970: entry.lastVisitTime / 1000),
                    visitCount: entry.visitCount
                )
                if let existing = latest[entry.url],
                   (existing.lastVisitDate ?? .distantPast) >= (page.lastVisitDate ?? .distantPast) {
                    continue
                }
                latest[entry.url] = page
            }
        }
        guard foundProfile else { return .notSynced }
        return .synced(latest.values.sorted {
            ($0.lastVisitDate ?? .distantPast, $1.url) > ($1.lastVisitDate ?? .distantPast, $0.url)
        })
    }

    // MARK: Whole-list sync

    private func replace(
        with message: HistorySyncMessage,
        profileName: String,
        now: Date
    ) throws -> Int {
        guard let syncID = message.syncID,
              SyncedBookmarkStore.isValidProfileID(syncID),
              let chunkIndex = message.chunkIndex, chunkIndex >= 0 else {
            throw StoreError.invalidMessage
        }
        let partial = directory.appendingPathComponent(
            "\(message.profileID).partial-\(syncID).json"
        )
        var file: ProfileFile
        if chunkIndex == 0 {
            // A sync that never finished leaves its chunks; a new one drops them
            try removeFiles(of: message.profileID, includingProfile: false)
            file = ProfileFile(
                version: 1,
                profileID: message.profileID,
                profileName: profileName,
                syncedAt: now,
                entries: []
            )
        } else {
            guard let saved = read(partial) else { throw StoreError.missingChunk }
            file = saved
        }
        file.entries = Self.merged(file.entries, Self.valid(message.entries ?? []))
        guard message.isFinal == true else {
            try save(file, to: partial)
            return file.entries.count
        }
        let count = try write(file, profileName: profileName, now: now)
        try? FileManager.default.removeItem(at: partial)
        return count
    }

    // MARK: Files

    private func profileFile(_ profileID: String) -> URL {
        directory.appendingPathComponent(profileID + ".json")
    }

    private func read(_ file: URL) -> ProfileFile? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ProfileFile.self, from: data)
    }

    private func write(_ file: ProfileFile, profileName: String, now: Date) throws -> Int {
        let saved = ProfileFile(
            version: 1,
            profileID: file.profileID,
            profileName: profileName,
            syncedAt: now,
            entries: file.entries
        )
        try save(saved, to: profileFile(file.profileID))
        return saved.entries.count
    }

    private func save(_ file: ProfileFile, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(file).write(to: url, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }

    private func removeFiles(of profileID: String, includingProfile: Bool) throws {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        for file in files {
            let name = file.lastPathComponent
            if name.hasPrefix(profileID + ".partial-")
                || (includingProfile && name == profileID + ".json") {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: Entries

    /// Pages the search can insert: web addresses of a bounded length
    static func valid(_ entries: [HistorySyncMessage.Entry]) -> [HistorySyncMessage.Entry] {
        entries.compactMap { entry in
            guard entry.url.count <= maximumURLLength,
                  let url = URL(string: entry.url),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  url.host?.isEmpty == false,
                  entry.lastVisitTime.isFinite, entry.lastVisitTime >= 0 else {
                return nil
            }
            return HistorySyncMessage.Entry(
                url: entry.url,
                title: String(entry.title.prefix(maximumTitleLength)),
                lastVisitTime: entry.lastVisitTime,
                visitCount: max(entry.visitCount, 0)
            )
        }
    }

    /// One entry per page: a later visit takes Chrome's newer count and
    /// title; the newest pages are kept up to the limit
    static func merged(
        _ existing: [HistorySyncMessage.Entry],
        _ incoming: [HistorySyncMessage.Entry]
    ) -> [HistorySyncMessage.Entry] {
        var byURL: [String: HistorySyncMessage.Entry] = [:]
        for entry in existing + incoming {
            guard let previous = byURL[entry.url] else {
                byURL[entry.url] = entry
                continue
            }
            let newer = entry.lastVisitTime >= previous.lastVisitTime ? entry : previous
            byURL[entry.url] = HistorySyncMessage.Entry(
                url: entry.url,
                title: newer.title.isEmpty
                    ? (entry.title.isEmpty ? previous.title : entry.title)
                    : newer.title,
                lastVisitTime: newer.lastVisitTime,
                visitCount: entry.lastVisitTime == previous.lastVisitTime
                    ? max(entry.visitCount, previous.visitCount)
                    : newer.visitCount
            )
        }
        return Array(byURL.values
            .sorted { ($0.lastVisitTime, $1.url) > ($1.lastVisitTime, $0.url) }
            .prefix(maximumEntryCount))
    }
}
