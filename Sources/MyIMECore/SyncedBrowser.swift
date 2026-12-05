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
}
