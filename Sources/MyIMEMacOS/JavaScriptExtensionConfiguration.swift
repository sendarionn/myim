import Foundation
import MyIMECore

/// The pages searched, from the setting, or without one from the script
/// defining it
enum JavaScriptExtensionConfiguration {
    typealias Destination = StandardFeatureSettings.SearchDestination

    static func webSearchURL() -> String {
        url(of: .webSearch)
    }

    /// Nil, with nothing looked up or shown, while no page is used
    static func externalInformationURL(project: String) -> String? {
        guard usesExternalInformation else { return nil }
        return url(of: .externalInformation)
            .replacingOccurrences(of: "{project}", with: encoded(project))
    }

    /// Kept as the script being left out of use, as it was before the panel
    /// had settings of its own
    static var usesExternalInformation: Bool {
        get {
            JavaScriptExtensionClient.isEnabled(
                fileName: Destination.externalInformation.fileName
            )
        }
        set {
            JavaScriptExtensionClient.setEnabled(
                newValue,
                fileName: Destination.externalInformation.fileName
            )
        }
    }

    static func url(of destination: Destination) -> String {
        if let url = StandardFeatureSettings().url(destination) { return url }
        // An edited script in the user's folder; one without a URL uses the
        // fallback, as the bundled one is not in use
        if destination == .externalInformation
            || JavaScriptExtensionClient.isEnabled(fileName: destination.fileName),
           let source = script(
            destination.fileName,
            in: JavaScriptExtensionClient.userExtensionDirectory
           ) {
            return definedURL(in: source) ?? fallbackURL(of: destination)
        }
        return bundledURL(of: destination)
    }

    static func hasUserScript(of destination: Destination) -> Bool {
        guard let directory = JavaScriptExtensionClient.userExtensionDirectory
        else { return false }
        return FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(destination.fileName).path
        )
    }

    static func bundledURL(of destination: Destination) -> String {
        script(
            destination.fileName,
            in: JavaScriptExtensionClient.builtInExtensionDirectory
        ).flatMap(definedURL) ?? fallbackURL(of: destination)
    }

    private static func fallbackURL(of destination: Destination) -> String {
        switch destination {
        case .webSearch:
            SearchURLTemplate.defaultValue
        case .externalInformation:
            "https://ja.wikipedia.org/w/index.php?search=%s"
        }
    }

    private static func script(_ fileName: String, in directory: URL?) -> String? {
        directory.flatMap {
            try? String(
                contentsOf: $0.appendingPathComponent(fileName),
                encoding: .utf8
            )
        }
    }

    private static func definedURL(in source: String) -> String? {
        let marker = "// @myim-url "
        return source.split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(30)
            .compactMap { line -> String? in
                let text = String(line)
                guard text.hasPrefix(marker) else { return nil }
                let value = String(text.dropFirst(marker.count))
                    .trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }
            .first
    }

    private static func encoded(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
