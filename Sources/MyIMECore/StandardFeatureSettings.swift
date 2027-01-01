import Foundation

/// What the user changed of the standard features the bundled scripts
/// provide. Only changes are kept: without one, the script's own formats and
/// the URL defined in effect are used
public struct StandardFeatureSettings {
    /// The formats of one kind, in order. The raw value is the name the
    /// scripts read them by in `context.settings`. Those of a date and a time
    /// are used alone and, with a separator between them, at both ends of a
    /// range
    public enum FormatKind: String, CaseIterable, Identifiable, Sendable {
        case date = "dateFormats"
        case era = "eraFormats"
        case time = "timeFormats"
        case separator = "rangeSeparators"
        /// Whole ranges set before that cannot be set apart, such as `M/D〜D`
        case formerDateRange = "formerDateRangeFormats"
        case formerTimeRange = "formerTimeRangeFormats"

        public var id: Self { self }

        /// Only kept and not added to, so there may be none
        public var isFormer: Bool {
            self == .formerDateRange || self == .formerTimeRange
        }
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

    /// Of those added in the settings; more can be kept from before
    public static let maximumFormatCount = 30
    public static let maximumFormatLength = 64

    /// The settings of each use, from before they were brought together. The
    /// values stay as they were: the scripts tell by them which formats the
    /// selection history was kept for, and the user's own may read them
    private static let formerCurrentTimeName = "currentTimeFormats"
    private static let formerDateRangeName = "dateRangeFormats"
    private static let formerTimeRangeName = "timeRangeFormats"
    private static let unifiedName = "dateTimeFormatsUnified"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Nil while the script's own formats are used
    public func formats(_ kind: FormatKind) -> [String]? {
        formats(named: kind.rawValue)
    }

    private func formats(named name: String) -> [String]? {
        guard let formats = defaults.stringArray(forKey: Self.key(name)),
              !formats.isEmpty else { return nil }
        return formats
    }

    public func setFormats(_ formats: [String]?, for kind: FormatKind) {
        save(formats?.isEmpty == false ? formats : nil, forKey: kind.rawValue)
    }

    /// Brings the formats set for each use together, once: what is edited or
    /// deleted afterwards never comes back. Stopped halfway, it gives the
    /// same formats when done again
    public func unifyDateTimeFormats() {
        guard !defaults.bool(forKey: Self.key(Self.unifiedName)) else { return }
        let unified = FormerDateTimeFormats(
            date: formats(.date),
            currentTime: formats(named: Self.formerCurrentTimeName),
            time: formats(.time),
            dateRange: formats(named: Self.formerDateRangeName),
            timeRange: formats(named: Self.formerTimeRangeName)
        ).unified()
        for (kind, formats) in unified {
            setFormats(formats, for: kind)
        }
        save(true, forKey: Self.unifiedName)
    }

    /// Given to the scripts as data. The URLs are not among them, as the
    /// user's own extensions have no use for them
    public var scriptSettings: [String: [String]] {
        var settings: [String: [String]] = [:]
        for kind in FormatKind.allCases {
            settings[kind.rawValue] = formats(kind)
        }
        for name in [
            Self.formerCurrentTimeName,
            Self.formerDateRangeName,
            Self.formerTimeRangeName
        ] {
            settings[name] = formats(named: name)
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
