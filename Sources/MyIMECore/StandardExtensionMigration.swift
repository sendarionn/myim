import Foundation

/// Moves from the copies of the bundled scripts in the user's folder to the
/// ones in the app. Unedited copies go away. An edited one whose only
/// changes are its URL or its lists of formats is carried over to the
/// settings and backed up; any other stays, and is used in place of the
/// bundled one. The scripts are only read as text and never run for this
public enum StandardExtensionMigration {
    /// Can be repeated: a setting made since is never replaced, and a file
    /// is taken away only once its values are in the settings
    public static func migrate(
        from sourceDirectory: URL,
        into destinationDirectory: URL,
        disabledFileNames: Set<String>,
        settings: StandardFeatureSettings,
        fileManager: FileManager = .default
    ) throws -> DefaultExtensionInstallReport {
        let report = try DefaultExtensionInstaller.installIfNeeded(
            from: sourceDirectory,
            into: destinationDirectory,
            copiesDefaults: false,
            fileManager: fileManager
        )
        var carriedOver = Set<String>()
        for status in report.statuses {
            let fileName = status.fileName
            guard [.bundledModified, .updateAvailable, .updateKept]
                .contains(status.state),
                  let text = try? String(
                    contentsOf: destinationDirectory
                        .appendingPathComponent(fileName),
                    encoding: .utf8
                  ) else { continue }
            let lines = DefaultExtensionInstaller.lines(of: text)
            let known = try DefaultExtensionInstaller.knownDefaults(
                fileName: fileName,
                in: sourceDirectory,
                fileManager: fileManager
            )
            let isCarriedOver: Bool
            switch fileName {
            case StandardFeatureSettings.SearchDestination
                .externalInformation.fileName:
                isCarriedOver = carryOverURL(
                    of: .externalInformation,
                    in: lines,
                    known: known,
                    settings: settings
                )
            case StandardFeatureSettings.SearchDestination.webSearch.fileName:
                // Left out of use, its URL is not in effect
                isCarriedOver = !disabledFileNames.contains(fileName)
                    && carryOverURL(
                        of: .webSearch,
                        in: lines,
                        known: known,
                        settings: settings
                    )
            case "datetime.js":
                // One the user chose to keep stays as it is
                isCarriedOver = status.state != .updateKept
                    && carryOverFormats(
                        in: lines,
                        known: known,
                        settings: settings
                    )
            default:
                isCarriedOver = false
            }
            if isCarriedOver { carriedOver.insert(fileName) }
        }
        guard !carriedOver.isEmpty else { return report }
        return try DefaultExtensionInstaller.resolveConflicts(
            fileNames: carriedOver,
            resolution: .update,
            from: sourceDirectory,
            into: destinationDirectory,
            copiesDefaults: false,
            fileManager: fileManager
        )
    }

    // MARK: URL

    private static let urlMarker = "// @myim-url "

    private static func carryOverURL(
        of destination: StandardFeatureSettings.SearchDestination,
        in lines: [String],
        known: [[String]],
        settings: StandardFeatureSettings
    ) -> Bool {
        let local = splitURL(lines)
        guard let url = local.url,
              known.contains(where: { splitURL($0).rest == local.rest }),
              SearchURLTemplate.isUsable(
                url.replacingOccurrences(of: "{project}", with: "")
              ) else { return false }
        if let saved = settings.url(destination) { return saved == url }
        settings.setURL(url, for: destination)
        return true
    }

    private static func splitURL(
        _ lines: [String]
    ) -> (url: String?, rest: [String]) {
        var url: String?
        var rest: [String] = []
        for line in lines {
            if url == nil, line.hasPrefix(urlMarker) {
                url = String(line.dropFirst(urlMarker.count))
                    .trimmingCharacters(in: .whitespaces)
                rest.append(urlMarker)
            } else {
                rest.append(line)
            }
        }
        return (url, rest)
    }

    // MARK: Formats

    /// The lists earlier versions of `datetime.js` had written in them
    private static let formatLists: [
        (name: String, kind: StandardFeatureSettings.FormatKind)
    ] = [("dateFormats", .date), ("timeFormats", .currentTime)]

    private static func carryOverFormats(
        in lines: [String],
        known: [[String]],
        settings: StandardFeatureSettings
    ) -> Bool {
        let local = splitFormats(lines)
        guard local.formats.count == formatLists.count,
              let original = known.map(splitFormats)
                .first(where: { $0.rest == local.rest }) else { return false }
        var changes: [(StandardFeatureSettings.FormatKind, [String])] = []
        for list in formatLists {
            guard let formats = local.formats[list.name],
                  formats != original.formats[list.name] else { continue }
            let saved = settings.formats(list.kind)
            guard isUsable(formats, as: list.kind),
                  saved == nil || saved == formats else { return false }
            changes.append((list.kind, formats))
        }
        for (kind, formats) in changes {
            settings.setFormats(formats, for: kind)
        }
        return true
    }

    /// Only lists written on one line with double quotes are read
    private static func splitFormats(
        _ lines: [String]
    ) -> (formats: [String: [String]], rest: [String]) {
        var formats: [String: [String]] = [:]
        var rest: [String] = []
        for line in lines {
            let statement = line.trimmingCharacters(
                in: CharacterSet(charactersIn: " \t;")
            )
            let list = formatLists.first {
                formats[$0.name] == nil
                    && statement.hasPrefix("const \($0.name) = [")
            }
            if let list,
               let values = try? JSONDecoder().decode(
                [String].self,
                from: Data(statement.dropFirst("const \(list.name) = ".count).utf8)
               ) {
                formats[list.name] = values
                rest.append(list.name)
            } else {
                rest.append(line)
            }
        }
        return (formats, rest)
    }

    /// Whether the settings give the same candidates as the list did
    private static func isUsable(
        _ formats: [String],
        as kind: StandardFeatureSettings.FormatKind
    ) -> Bool {
        guard !formats.isEmpty,
              formats.count <= StandardFeatureSettings.maximumFormatCount,
              Set(formats).count == formats.count else { return false }
        return formats.allSatisfy { format in
            guard format.count <= StandardFeatureSettings.maximumFormatLength,
                  format == format.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return false }
            if kind == .date {
                return ["YY", "M", "D", "E"].contains { format.contains($0) }
            }
            // The settings offer others at some minutes only
            return format.contains("H") && format.contains("m")
                && !format.contains("半")
        }
    }
}
