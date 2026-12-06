import Foundation

/// The browser a synced profile belongs to. Each browser's profiles are
/// kept in files of their own, so one browser's sync or removal never
/// touches another's, even for profiles of the same name
public enum SyncedBrowser: String, Codable, CaseIterable, Sendable {
    case chrome
    case firefox

    /// What a message says; a message without it is Chrome's, as the
    /// extension sent before Firefox was supported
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
        case .firefox: "Firefox"
        }
    }

    /// The file name, without `.json`, a profile's data is kept under:
    /// Chrome's is its profile ID, as before, so data synced earlier is
    /// read as it is; another browser's has the browser first
    public func fileStem(profileID: String) -> String {
        self == .chrome ? profileID : "\(rawValue)-\(profileID)"
    }

    /// The browser whose profile a file name, without `.json`, belongs to:
    /// another browser's has its name first, and the rest are Chrome's
    public init(fileStem: String) {
        self = Self.allCases.first {
            $0 != .chrome && fileStem.hasPrefix("\($0.rawValue)-")
        } ?? .chrome
    }

    /// The profile files of the directory that the browser's search reads,
    /// told apart by name so another browser's are never decoded; nil when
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
