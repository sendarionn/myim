import CryptoKit
import Foundation

public enum DefaultExtensionUpdateState: Equatable, Sendable {
    case bundledCurrent
    case bundledModified
    case updateAvailable
    case updateKept
    case userExtension
}

public struct DefaultExtensionStatus: Equatable, Sendable {
    public let fileName: String
    public let state: DefaultExtensionUpdateState

    public init(fileName: String, state: DefaultExtensionUpdateState) {
        self.fileName = fileName
        self.state = state
    }
}

public struct DefaultExtensionInstallReport: Equatable, Sendable {
    public let statuses: [DefaultExtensionStatus]

    public init(statuses: [DefaultExtensionStatus]) {
        self.statuses = statuses
    }

    public var conflicts: [DefaultExtensionStatus] {
        statuses.filter { $0.state == .updateAvailable }
    }
}

public enum DefaultExtensionConflictResolution: Sendable {
    case update
    case keep
}

/// What the update dialog changed: the files after the choices, and the
/// files that could not be updated, which stay in conflict
public struct DefaultExtensionChoiceOutcome: Sendable {
    public let report: DefaultExtensionInstallReport
    public let failures: [String]

    public init(report: DefaultExtensionInstallReport, failures: [String]) {
        self.report = report
        self.failures = failures
    }
}

/// Whether the update dialog is shown now. It is shown once per launch of
/// myim and only for bundled extensions in conflict, never while text is
/// being composed or outside the user's own screen session
public enum DefaultExtensionUpdatePrompt {
    public enum Action: Equatable, Sendable {
        case none
        /// The user's session is not on the screen; asked again when it is
        case waitForSession
        /// Text is being composed; asked again a little later
        case retryLater
        case present([String])
    }

    public static func action(
        conflicts: [String],
        hasPresented: Bool,
        isPresenting: Bool,
        isSessionOnConsole: Bool,
        isComposing: Bool
    ) -> Action {
        guard !hasPresented, !isPresenting, !conflicts.isEmpty else { return .none }
        guard isSessionOnConsole else { return .waitForSession }
        guard !isComposing else { return .retryLater }
        return .present(conflicts.sorted())
    }
}

/// Keeps the copies of the bundled scripts in the user's folder in step with
/// the app. With `copiesDefaults` false, as myim uses it, the bundled scripts
/// run from the app: nothing is copied, unedited copies of earlier versions
/// are removed, and only edited ones stay, in place of the bundled ones
public enum DefaultExtensionInstaller {
    /// Retained only to avoid repeating cleanup of retired bundled extensions
    public static let markerName = ".myim-default-extensions-installed-v22"
    public static let manifestName = ".myim-default-extensions.json"

    private static let operationLock = NSLock()

    private struct Manifest: Codable, Equatable {
        var version = 1
        var entries: [String: Entry] = [:]
    }

    private struct Entry: Codable, Equatable {
        /// Bundled content from which an unmodified local file was installed
        var installedBundledHash: String?
        /// Bundled update which the user chose not to install
        var keptBundledHash: String?
    }

    @discardableResult
    public static func installIfNeeded(
        from sourceDirectory: URL,
        into destinationDirectory: URL,
        copiesDefaults: Bool = true,
        fileManager: FileManager = .default
    ) throws -> DefaultExtensionInstallReport {
        operationLock.lock()
        defer { operationLock.unlock() }
        return try install(
            from: sourceDirectory,
            into: destinationDirectory,
            copiesDefaults: copiesDefaults,
            fileManager: fileManager
        )
    }

    private static func install(
        from sourceDirectory: URL,
        into destinationDirectory: URL,
        copiesDefaults: Bool,
        fileManager: FileManager
    ) throws -> DefaultExtensionInstallReport {
        try fileManager.createDirectory(
            at: destinationDirectory,
            withIntermediateDirectories: true
        )
        var manifest = try loadManifest(from: destinationDirectory)
        let originalManifest = manifest
        let sourceFiles = try bundledScripts(
            in: sourceDirectory,
            fileManager: fileManager
        )
        var statuses: [DefaultExtensionStatus] = []

        for source in sourceFiles {
            let fileName = source.lastPathComponent
            let sourceData = try Data(contentsOf: source)
            let sourceHash = hash(sourceData)
            let destination = destinationDirectory
                .appendingPathComponent(fileName)
            let status = try reconcile(
                sourceData: sourceData,
                sourceHash: sourceHash,
                sourceDirectory: sourceDirectory,
                destination: destination,
                copiesDefaults: copiesDefaults,
                entry: &manifest.entries[fileName],
                fileManager: fileManager
            )
            statuses.append(DefaultExtensionStatus(
                fileName: fileName,
                state: status
            ))
        }

        try cleanUpRetiredDefaultsIfNeeded(
            in: destinationDirectory,
            fileManager: fileManager
        )
        let manifestURL = destinationDirectory.appendingPathComponent(
            manifestName
        )
        if manifest != originalManifest
            || !fileManager.fileExists(atPath: manifestURL.path) {
            try saveManifest(manifest, into: destinationDirectory)
        }

        let bundledNames = Set(sourceFiles.map(\.lastPathComponent))
        let userExtensions = try localScripts(
            in: destinationDirectory,
            fileManager: fileManager
        ).filter { !bundledNames.contains($0.lastPathComponent) }
        statuses.append(contentsOf: userExtensions.map {
            DefaultExtensionStatus(
                fileName: $0.lastPathComponent,
                state: .userExtension
            )
        })
        return DefaultExtensionInstallReport(
            statuses: statuses.sorted { $0.fileName < $1.fileName }
        )
    }

    @discardableResult
    public static func resolveConflicts(
        fileNames: Set<String>,
        resolution: DefaultExtensionConflictResolution,
        from sourceDirectory: URL,
        into destinationDirectory: URL,
        copiesDefaults: Bool = true,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws -> DefaultExtensionInstallReport {
        operationLock.lock()
        defer { operationLock.unlock() }
        guard !fileNames.isEmpty else {
            return try install(
                from: sourceDirectory,
                into: destinationDirectory,
                copiesDefaults: copiesDefaults,
                fileManager: fileManager
            )
        }
        var manifest = try loadManifest(from: destinationDirectory)
        for fileName in fileNames.sorted() {
            guard URL(fileURLWithPath: fileName).lastPathComponent == fileName,
                  fileName.lowercased().hasSuffix(".js") else { continue }
            let source = sourceDirectory.appendingPathComponent(fileName)
            let destination = destinationDirectory.appendingPathComponent(fileName)
            let sourceData = try Data(contentsOf: source)
            let localData = try Data(contentsOf: destination)
            let sourceHash = hash(sourceData)
            switch resolution {
            case .keep:
                var entry = manifest.entries[fileName] ?? Entry()
                entry.keptBundledHash = sourceHash
                manifest.entries[fileName] = entry
            case .update:
                try createBackup(
                    of: destination,
                    data: localData,
                    now: now,
                    fileManager: fileManager
                )
                try sourceData.write(to: destination, options: .atomic)
                manifest.entries[fileName] = Entry(
                    installedBundledHash: sourceHash,
                    keptBundledHash: nil
                )
            }
            try saveManifest(manifest, into: destinationDirectory)
        }
        return try install(
            from: sourceDirectory,
            into: destinationDirectory,
            copiesDefaults: copiesDefaults,
            fileManager: fileManager
        )
    }

    /// The choices made in the update dialog, file by file: a file chosen
    /// for updating is backed up and replaced, a file chosen for keeping
    /// is not asked about again until another bundled version comes. Only
    /// files still in conflict are changed, so a file edited or resolved
    /// while the dialog was open is left alone. A failed update records
    /// nothing, and the file stays in conflict
    public static func applyUpdateChoices(
        updating: Set<String>,
        keeping: Set<String>,
        from sourceDirectory: URL,
        into destinationDirectory: URL,
        copiesDefaults: Bool = true,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws -> DefaultExtensionChoiceOutcome {
        let pending = Set(try installIfNeeded(
            from: sourceDirectory,
            into: destinationDirectory,
            copiesDefaults: copiesDefaults,
            fileManager: fileManager
        ).conflicts.map(\.fileName))
        var failures: [String] = []
        for fileName in updating.intersection(pending).sorted() {
            do {
                try resolveConflicts(
                    fileNames: [fileName],
                    resolution: .update,
                    from: sourceDirectory,
                    into: destinationDirectory,
                    copiesDefaults: copiesDefaults,
                    fileManager: fileManager,
                    now: now
                )
            } catch {
                failures.append("\(fileName): \(error.localizedDescription)")
            }
        }
        for fileName in keeping.subtracting(updating).intersection(pending).sorted() {
            do {
                try resolveConflicts(
                    fileNames: [fileName],
                    resolution: .keep,
                    from: sourceDirectory,
                    into: destinationDirectory,
                    copiesDefaults: copiesDefaults,
                    fileManager: fileManager,
                    now: now
                )
            } catch {
                failures.append("\(fileName): \(error.localizedDescription)")
            }
        }
        return DefaultExtensionChoiceOutcome(
            report: try installIfNeeded(
                from: sourceDirectory,
                into: destinationDirectory,
                copiesDefaults: copiesDefaults,
                fileManager: fileManager
            ),
            failures: failures
        )
    }

    private static func reconcile(
        sourceData: Data,
        sourceHash: String,
        sourceDirectory: URL,
        destination: URL,
        copiesDefaults: Bool,
        entry: inout Entry?,
        fileManager: FileManager
    ) throws -> DefaultExtensionUpdateState {
        let bundledEntry = Entry(
            installedBundledHash: sourceHash,
            keptBundledHash: nil
        )
        guard fileManager.fileExists(atPath: destination.path) else {
            if copiesDefaults {
                try sourceData.write(to: destination, options: .atomic)
                entry = bundledEntry
            }
            return .bundledCurrent
        }

        let localData = try Data(contentsOf: destination)
        let localHash = hash(localData)
        let installedHash = entry?.installedBundledHash
        var isUnedited = localHash == sourceHash || localHash == installedHash
        if !isUnedited, installedHash == nil {
            isUnedited = try knownDefaults(
                fileName: destination.lastPathComponent,
                in: sourceDirectory,
                fileManager: fileManager
            ).contains(lines(of: String(decoding: localData, as: UTF8.self)))
        }
        if isUnedited {
            if !copiesDefaults {
                try fileManager.removeItem(at: destination)
            } else if localHash != sourceHash {
                try sourceData.write(to: destination, options: .atomic)
            }
            entry = bundledEntry
            return .bundledCurrent
        }
        if sourceHash == installedHash {
            return .bundledModified
        }
        if entry?.keptBundledHash == sourceHash {
            return .updateKept
        }
        entry = entry ?? Entry()
        return .updateAvailable
    }

    private static func bundledScripts(
        in directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        try localScripts(in: directory, fileManager: fileManager)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func localScripts(
        in directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension.lowercased() == "js" }
    }

    /// The bundled script and the earlier versions of it kept beside it as
    /// `<name>.previous`, `<name>.previous-2` and so on, line by line
    static func knownDefaults(
        fileName: String,
        in sourceDirectory: URL,
        fileManager: FileManager
    ) throws -> [[String]] {
        try fileManager.contentsOfDirectory(
            at: sourceDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter {
            $0.lastPathComponent == fileName
                || $0.lastPathComponent.hasPrefix(fileName + ".previous")
        }.map { lines(of: String(decoding: try Data(contentsOf: $0), as: UTF8.self)) }
    }

    /// Without the space at the end of lines and of the file, which changes
    /// nothing in a script
    static func lines(of text: String) -> [String] {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .map { line in
                String(line.reversed().drop(while: \.isWhitespace).reversed())
            }
    }

    private static func loadManifest(from directory: URL) throws -> Manifest {
        let file = directory.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: file.path) else {
            return Manifest()
        }
        return try JSONDecoder().decode(
            Manifest.self,
            from: Data(contentsOf: file)
        )
    }

    private static func saveManifest(
        _ manifest: Manifest,
        into directory: URL
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(
            to: directory.appendingPathComponent(manifestName),
            options: .atomic
        )
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func createBackup(
        of file: URL,
        data: Data,
        now: Date,
        fileManager: FileManager
    ) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let prefix = file.lastPathComponent + ".backup-"
        var backup = file.deletingLastPathComponent().appendingPathComponent(
            prefix + formatter.string(from: now)
        )
        if fileManager.fileExists(atPath: backup.path) {
            backup = file.deletingLastPathComponent().appendingPathComponent(
                prefix + UUID().uuidString
            )
        }
        try data.write(to: backup, options: .atomic)
        try pruneBackups(
            withPrefix: prefix,
            in: file.deletingLastPathComponent(),
            keeping: 5,
            fileManager: fileManager
        )
    }

    private static func pruneBackups(
        withPrefix prefix: String,
        in directory: URL,
        keeping limit: Int,
        fileManager: FileManager
    ) throws {
        let backups = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ).filter { $0.lastPathComponent.hasPrefix(prefix) }
        let dated = try backups.map { file in
            let values = try file.resourceValues(forKeys: [.contentModificationDateKey])
            return (file, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for old in dated.dropFirst(limit) {
            try fileManager.removeItem(at: old.0)
        }
    }

    private static func cleanUpRetiredDefaultsIfNeeded(
        in destinationDirectory: URL,
        fileManager: FileManager
    ) throws {
        let marker = destinationDirectory.appendingPathComponent(markerName)
        guard !fileManager.fileExists(atPath: marker.path) else { return }
        try removeDeprecatedCalendarEventExtension(
            from: destinationDirectory.appendingPathComponent("calendar.js"),
            fileManager: fileManager
        )
        try removeDeprecatedSymbolsExtension(
            from: destinationDirectory.appendingPathComponent("symbols.js"),
            fileManager: fileManager
        )
        try Data().write(to: marker, options: .atomic)
    }

    private static func removeDeprecatedSymbolsExtension(
        from fileURL: URL,
        fileManager: FileManager
    ) throws {
        guard fileManager.fileExists(atPath: fileURL.path),
              let script = try? String(contentsOf: fileURL, encoding: .utf8)
        else { return }
        let previousDefault = """
        function candidates(context) {
          const input = context.input.toLowerCase()
          return symbolNames[input] || []
        }

        const symbolNames = {
          "ongusutoro-mu": ["Å"],
          "ongusutoroomu": ["Å"],
          "be-ta": ["β"],
          "beeta": ["β"]
        }
        """
        guard script.trimmingCharacters(in: .whitespacesAndNewlines)
            == previousDefault.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return }
        try fileManager.removeItem(at: fileURL)
    }

    private static func removeDeprecatedCalendarEventExtension(
        from fileURL: URL,
        fileManager: FileManager
    ) throws {
        guard fileManager.fileExists(atPath: fileURL.path),
              let script = try? String(contentsOf: fileURL, encoding: .utf8),
              script.contains("context.input === \"calendar-event\""),
              script.contains("formatCalendarEvent") else { return }
        try fileManager.removeItem(at: fileURL)
    }
}
