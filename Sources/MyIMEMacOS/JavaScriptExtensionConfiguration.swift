import Foundation
import MyIMECore

enum JavaScriptExtensionConfiguration {
    /// Written by the user to have a page shown beside the candidates; myim
    /// brings none
    static let externalInformationFileName = "external-information.js"

    static func webSearchURL() -> String {
        metadata("myim-url", in: "websearch.js")
            ?? SearchURLTemplate.defaultValue
    }

    /// Nil, with nothing looked up or shown, unless the user's extension
    /// defines a page and is in use
    static func externalInformationURL(project: String) -> String? {
        metadata("myim-url", in: externalInformationFileName)?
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
