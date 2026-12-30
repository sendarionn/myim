import Foundation

/// What the user changed of the standard features the bundled scripts
/// provide. Only changes are kept: without one, the script's own formats and
/// the URL defined in effect are used
public struct StandardFeatureSettings {
    /// The formats of one kind, in order. The raw value is the name the
    /// scripts read them by in `context.settings`
    public enum FormatKind: String, CaseIterable, Identifiable, Sendable {
        case date = "dateFormats"
        case currentTime = "currentTimeFormats"
        case time = "timeFormats"
        case dateRange = "dateRangeFormats"
        case timeRange = "timeRangeFormats"
        case era = "eraFormats"

        public var id: Self { self }
    }

    public enum SearchDestination: String, Sendable {
        case webSearch = "webSearchURL"
        case externalInformation = "externalInformationURL"

        /// The script defining the URL without a setting
        public var fileName: String {
            switch self {
            case .webSearch: "websearch.js"
            case .externalInformation: "external-information.js"
            }
        }
    }

    public static let maximumFormatCount = 30
    public static let maximumFormatLength = 64

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Nil while the script's own formats are used
    public func formats(_ kind: FormatKind) -> [String]? {
        guard let formats = defaults.stringArray(forKey: Self.key(kind.rawValue)),
              !formats.isEmpty else { return nil }
        return formats
    }

    public func setFormats(_ formats: [String]?, for kind: FormatKind) {
        save(formats?.isEmpty == false ? formats : nil, forKey: kind.rawValue)
    }

    /// Given to the scripts as data. The URLs are not among them, as the
    /// user's own extensions have no use for them
    public var scriptSettings: [String: [String]] {
        var settings: [String: [String]] = [:]
        for kind in FormatKind.allCases {
            settings[kind.rawValue] = formats(kind)
        }
        return settings
    }

    /// Nil while the URL defined by the script is used
    public func url(_ destination: SearchDestination) -> String? {
        defaults.string(forKey: Self.key(destination.rawValue))
    }

    public func setURL(_ url: String?, for destination: SearchDestination) {
        save(url, forKey: destination.rawValue)
    }

    private static func key(_ name: String) -> String {
        "StandardFeature.\(name)"
    }

    private func save(_ value: Any?, forKey name: String) {
        if let value {
            defaults.set(value, forKey: Self.key(name))
        } else {
            defaults.removeObject(forKey: Self.key(name))
        }
        defaults.synchronize()
    }
}
