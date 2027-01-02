/// What can be turned off for the application typed in. The raw values are
/// saved
public enum ApplicationFeature: String, CaseIterable, Hashable, Identifiable, Sendable {
    case nextInput
    case fuzzyCandidate
    case translation
    case externalInformation
    case systemDictionary

    public var id: Self { self }

    public var diagnosticFeature: InputDiagnosticFeature {
        switch self {
        case .nextInput: .nextInput
        case .fuzzyCandidate: .fuzzyCandidate
        case .translation: .translation
        case .externalInformation: .externalInformationPanel
        case .systemDictionary: .dictionaryPanel
        }
    }
}

/// An application the user registered, and what is turned off in it
public struct ApplicationExclusion: Equatable, Identifiable, Sendable {
    public let bundleIdentifier: String
    /// Shown in the settings, also once the application is gone
    public let name: String
    public fileprivate(set) var disabledFeatures: Set<ApplicationFeature>

    public var id: String { bundleIdentifier }

    public init(
        bundleIdentifier: String,
        name: String,
        disabledFeatures: Set<ApplicationFeature> = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.disabledFeatures = disabledFeatures
    }
}

/// The applications registered, in the order they were, each once
public struct ApplicationExclusionList: Equatable, Sendable {
    public private(set) var applications: [ApplicationExclusion] = []

    public init() {}

    /// Registering an application turns nothing off in it; one registered
    /// already stays as it is
    public mutating func add(_ application: ApplicationExclusion) {
        guard !application.bundleIdentifier.isEmpty,
              index(of: application.bundleIdentifier) == nil else { return }
        applications.append(application)
    }

    public mutating func remove(_ bundleIdentifier: String) {
        applications.removeAll { $0.bundleIdentifier == bundleIdentifier }
    }

    public mutating func setDisabled(
        _ isDisabled: Bool,
        _ feature: ApplicationFeature,
        in bundleIdentifier: String
    ) {
        guard let index = index(of: bundleIdentifier) else { return }
        if isDisabled {
            applications[index].disabledFeatures.insert(feature)
        } else {
            applications[index].disabledFeatures.remove(feature)
        }
    }

    /// Nothing is turned off in an application that is not known
    public func disabledFeatures(
        in bundleIdentifier: String?
    ) -> Set<ApplicationFeature> {
        guard let bundleIdentifier,
              let index = index(of: bundleIdentifier) else { return [] }
        return applications[index].disabledFeatures
    }

    private func index(of bundleIdentifier: String) -> Int? {
        applications.firstIndex { $0.bundleIdentifier == bundleIdentifier }
    }
}

extension ApplicationExclusionList {
    private enum Key {
        static let bundleIdentifier = "BundleIdentifier"
        static let name = "Name"
        static let disabledFeatures = "DisabledFeatures"
    }

    /// As saved in the settings; entries that cannot be read are left out
    init(propertyList: [Any]) {
        for case let entry as [String: Any] in propertyList {
            guard let bundleIdentifier = entry[Key.bundleIdentifier] as? String
            else { continue }
            add(ApplicationExclusion(
                bundleIdentifier: bundleIdentifier,
                name: entry[Key.name] as? String ?? bundleIdentifier,
                disabledFeatures: Set(
                    (entry[Key.disabledFeatures] as? [String] ?? [])
                        .compactMap(ApplicationFeature.init(rawValue:))
                )
            ))
        }
    }

    var propertyList: [[String: Any]] {
        applications.map {
            [
                Key.bundleIdentifier: $0.bundleIdentifier,
                Key.name: $0.name,
                Key.disabledFeatures: $0.disabledFeatures.map(\.rawValue).sorted()
            ]
        }
    }
}
