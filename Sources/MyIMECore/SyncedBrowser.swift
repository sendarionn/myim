import Foundation

/// The browser a synced profile belongs to: Chrome alone. Firefox was
/// synced before and is no longer; its files, named with `firefox-` first,
/// are never read as Chrome's and are removed when myim is installed
public enum SyncedBrowser: String, Codable, CaseIterable, Sendable {
    case chrome

    /// The beginnings of the file names of browsers no longer synced
    static let retiredFilePrefixes = ["firefox-"]

    /// What a message says; a message without it is Chrome's, as the
    /// extension sent before it named the browser. Another browser is not
    /// taken
    public init?(messageValue: String?) {
        guard let messageValue else {
            self = .chrome
            return
        }
        self.init(rawValue: messageValue)
    }

    public var displayName: String {
        switch self {
        case .chrome: "Chrome"
        }
    }

    /// The file name, without `.json`, a profile's data is kept under: its
    /// profile ID, so data synced earlier is read as it is
    public func fileStem(profileID: String) -> String {
        profileID
    }

    /// The browser whose profile a file name, without `.json`, belongs to,
    /// or nil for a browser no longer synced
    public init?(fileStem: String) {
        guard !Self.retiredFilePrefixes.contains(where: { fileStem.hasPrefix($0) }) else {
            return nil
        }
        self = .chrome
    }

    /// The profile files of the directory that the browser's search reads,
    /// told apart by name so a retired browser's are never decoded; nil when
    /// the directory cannot be read. A sync still in progress, kept under
    /// a name that is not a profile ID, is not one of them
    public static func profileFiles(in directory: URL, of browser: Self) -> [URL]? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return files.filter { file in
            let stem = file.deletingPathExtension().lastPathComponent
            return file.pathExtension == "json"
                && SyncedBookmarkStore.isValidProfileID(stem)
                && Self(fileStem: stem) == browser
        }
    }
}
