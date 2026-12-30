import Foundation
import MyIMECore

enum JavaScriptExtensionConfiguration {
    /// Defines the page shown beside the candidates
    static let externalInformationFileName = "external-information.js"
    /// Used when the extension in use defines no page
    private static let defaultExternalInformationURL =
        "https://ja.wikipedia.org/w/index.php?search=%s"

    static func webSearchURL() -> String {
        metadata("myim-url", in: "websearch.js")
            ?? SearchURLTemplate.defaultValue
    }

    /// Nil, with nothing looked up or shown, while the extension is left
    /// out of use
    static func externalInformationURL(project: String) -> String? {
        guard JavaScriptExtensionClient.isEnabled(
            fileName: externalInformationFileName
        ) else { return nil }
        let template = metadata("myim-url", in: externalInformationFileName)
            ?? defaultExternalInformationURL
        return template
            .replacingOccurrences(of: "{project}", with: encoded(project))
    }

    private static func metadata(_ name: String, in fileName: String) -> String? {
        guard JavaScriptExtensionClient.isEnabled(fileName: fileName),
              let directory = JavaScriptExtensionClient
                .prepareUserExtensionDirectory(),
              let source = try? String(
                  contentsOf: directory.appendingPathComponent(fileName),
                  encoding: .utf8
              ) else {
            return nil
        }
        let marker = "// @\(name) "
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
