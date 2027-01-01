import Foundation
import MyIMECore
import os

actor JavaScriptExtensionClient {
    /// One of the user's own extensions
    struct ExtensionInfo: Sendable {
        let fileName: String
        let prefix: String?
        let isEnabled: Bool
        let status: JavaScriptExtensionStatus?
    }

    /// A standard feature taken over from when it was managed as an
    /// extension: edited, or left out of use
    struct InheritedStandardExtension: Sendable {
        let fileName: String
        /// The edited script is used in place of the bundled one
        let isEdited: Bool
        let isEnabled: Bool
        let status: JavaScriptExtensionStatus?
        let updateState: DefaultExtensionUpdateState
    }

    struct ExtensionInfos: Sendable {
        var items: [ExtensionInfo] = []
        var inherited: [InheritedStandardExtension] = []
        /// The edited standard scripts to ask about
        var conflicts: [String] = []
        var runtimeError: String?
    }

    struct FormatPreview: Sendable {
        let format: String
        let example: String
    }

    /// Selected text that is a date, a time, a year of an era, or a range of
    /// days or times
    struct DateTimeReconversion: Sendable {
        struct Format: Sendable {
            let value: String
            /// What a format of a range is learned by, never by its value
            let preferenceID: String?
        }

        /// The value as it is typed, which its formats are learned for; nil
        /// for a range
        let input: String?
        /// The other formats of the value, without the selected text
        let formats: [Format]
    }

    /// A bundled script reading selected text
    private struct DateTimeReader {
        let fileName: String
        let functionName: String
        /// An input the script runs for, with the text as a parameter;
        /// `datetime.js` runs for any and takes the text itself
        let input: String?
    }

    private static let dateReader = DateTimeReader(
        fileName: "datetime.js",
        functionName: "dateReconversion",
        input: nil
    )
    private static let otherDateTimeReaders = [
        DateTimeReader(
            fileName: "time.js",
            functionName: "timeReconversion",
            input: "time"
        ),
        DateTimeReader(
            fileName: "gengou.js",
            functionName: "eraReconversion",
            input: "gengou"
        )
    ]

    private static let disabledFileNamesDefaultsKey =
        "DisabledJavaScriptExtensionFileNames"
    private static let logger = Logger(
        subsystem: "com.sendarionn.myim",
        category: "javascript-extension"
    )
    /// The date and time candidates have no switch any more; extensions
    /// written for it, the user's own included, still read this value
    private static var candidateSettings: [String: [String]] {
        formatSettings.merging(["dateTimeCandidatesEnabled": ["true"]]) { $1 }
    }
    /// Read for every request, so a change is used from the next candidates
    private static var formatSettings: [String: [String]] {
        StandardFeatureSettings().scriptSettings
    }
    private var restartPolicy = ExtensionHostRestartPolicy()
    private static let executionTimeoutMilliseconds = 100
    private static let coldStartTimeoutMilliseconds = 2_000

    private struct PendingRequest {
        let continuation: CheckedContinuation<JavaScriptExtensionResponse?, Never>
        let timeout: Task<Void, Never>
    }

    private var process: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var outputBuffer = Data()
    private var pending: [UUID: PendingRequest] = [:]
    private var latestStatuses: [String: JavaScriptExtensionStatus] = [:]
    private var latestRuntimeError: String?

    deinit {
        process?.terminate()
    }

    nonisolated static var userExtensionDirectory: URL? {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first?
            .appendingPathComponent("myim", isDirectory: true)
            .appendingPathComponent("Extensions", isDirectory: true)
    }

    /// The scripts of the standard features, run from the app
    nonisolated static var builtInExtensionDirectory: URL? {
        Bundle.main.resourceURL?
            .appendingPathComponent("Extensions", isDirectory: true)
    }

    /// Makes the folder of the user's own extensions, and moves copies of
    /// the standard scripts earlier versions put in it to the ones in the app
    @discardableResult
    nonisolated static func prepareUserExtensionDirectory() -> URL? {
        guard let user = userExtensionDirectory else { return nil }
        if migrateStandardExtensions(in: user) == nil {
            try? FileManager.default.createDirectory(
                at: user,
                withIntermediateDirectories: true
            )
        }
        return user
    }

    private nonisolated static func migrateStandardExtensions(
        in user: URL
    ) -> DefaultExtensionInstallReport? {
        guard let builtIn = builtInExtensionDirectory else { return nil }
        do {
            return try StandardExtensionMigration.migrate(
                from: builtIn,
                into: user,
                disabledFileNames: disabledFileNames,
                settings: StandardFeatureSettings()
            )
        } catch {
            NSLog("標準機能への移行に失敗: %@", error.localizedDescription)
            return nil
        }
    }

    nonisolated static func setEnabled(_ enabled: Bool, fileName: String) {
        var disabled = disabledFileNames
        if enabled {
            disabled.remove(fileName)
        } else {
            disabled.insert(fileName)
        }
        UserDefaults.standard.set(
            disabled.sorted(),
            forKey: disabledFileNamesDefaultsKey
        )
        // Installing ends myim without notice
        UserDefaults.standard.synchronize()
    }

    nonisolated static func isEnabled(fileName: String) -> Bool {
        !disabledFileNames.contains(fileName)
    }

    /// The switch of the external information panel is gone. Turned off, no
    /// page is used until one is chosen in the settings; done once, as the
    /// saved value is then removed
    nonisolated static func migrateExternalInformationPanelSetting() {
        let key = "ExternalInformationPanelEnabled"
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) != nil else { return }
        if !defaults.bool(forKey: key) {
            JavaScriptExtensionConfiguration.usesExternalInformation = false
        }
        defaults.removeObject(forKey: key)
    }

    func extensionInfos() -> ExtensionInfos {
        guard let directory = Self.userExtensionDirectory else {
            return ExtensionInfos(runtimeError: "拡張フォルダが見つかりません")
        }
        let updateStates = Self.extensionUpdateStates(in: directory)
        let files = Self.scripts(in: directory)
        let standardNames = Self.scripts(in: Self.builtInExtensionDirectory)
            .map(\.lastPathComponent)
        let disabled = Self.disabledFileNames
        let items = files
            .filter { !standardNames.contains($0.lastPathComponent) }
            .map { file -> ExtensionInfo in
                let source = try? String(contentsOf: file, encoding: .utf8)
                return ExtensionInfo(
                    fileName: file.lastPathComponent,
                    prefix: source.flatMap(Self.prefixMetadata),
                    isEnabled: !disabled.contains(file.lastPathComponent),
                    status: latestStatuses[file.lastPathComponent]
                )
            }
        let editedNames = Set(files.map(\.lastPathComponent))
            .intersection(standardNames)
        let inherited = standardNames
            .filter { fileName in
                let isEdited = editedNames.contains(fileName)
                guard disabled.contains(fileName) else { return isEdited }
                switch fileName {
                case StandardFeatureSettings.SearchDestination
                    .externalInformation.fileName:
                    // Chosen as the page in the settings of the panel
                    return false
                case StandardFeatureSettings.SearchDestination
                    .webSearch.fileName:
                    return isEdited
                default:
                    return true
                }
            }
            .map { fileName in
                InheritedStandardExtension(
                    fileName: fileName,
                    isEdited: editedNames.contains(fileName),
                    isEnabled: !disabled.contains(fileName),
                    status: latestStatuses[fileName],
                    updateState: updateStates[fileName] ?? .bundledModified
                )
            }
        return ExtensionInfos(
            items: items,
            inherited: inherited,
            conflicts: updateStates.filter { $0.value == .updateAvailable }
                .map(\.key).sorted(),
            runtimeError: latestRuntimeError
        )
    }

    private nonisolated static func scripts(in directory: URL?) -> [URL] {
        guard let directory else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? [])
            .filter { $0.pathExtension.lowercased() == "js" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Backs up an edited standard script and uses the bundled one again
    func useBundledExtension(_ fileName: String) -> String? {
        guard let source = Self.builtInExtensionDirectory,
              let destination = Self.userExtensionDirectory else {
            return "拡張フォルダが見つかりません"
        }
        defer { reload() }
        do {
            try DefaultExtensionInstaller.resolveConflicts(
                fileNames: [fileName],
                resolution: .update,
                from: source,
                into: destination,
                copiesDefaults: false
            )
            return nil
        } catch {
            return "\(fileName)の切り替え失敗：\(error.localizedDescription)"
        }
    }

    /// The standard scripts edited locally that have a newer bundled
    /// version, after those that can be are carried over to the settings
    nonisolated static func defaultExtensionConflicts() -> [String] {
        guard let destination = userExtensionDirectory else { return [] }
        return extensionUpdateStates(in: destination)
            .filter { $0.value == .updateAvailable }
            .map(\.key)
            .sorted()
    }

    /// The choices of the update dialog; the host reads the files again,
    /// so an updated extension is used from the next candidates
    func applyExtensionUpdateChoices(
        updating: Set<String>,
        keeping: Set<String>
    ) -> String? {
        guard let source = Self.builtInExtensionDirectory,
              let destination = Self.userExtensionDirectory else {
            return "拡張フォルダが見つかりません"
        }
        let failures: [String]
        do {
            failures = try DefaultExtensionInstaller.applyUpdateChoices(
                updating: updating,
                keeping: keeping,
                from: source,
                into: destination,
                copiesDefaults: false
            ).failures
        } catch {
            failures = [error.localizedDescription]
        }
        reload()
        guard !failures.isEmpty else { return nil }
        return "標準機能への切り替え失敗\n" + failures.joined(separator: "\n")
    }

    func reload() {
        latestStatuses.removeAll()
        latestRuntimeError = nil
        stopHost()
    }

    func validateExtensions() async {
        _ = await candidates(
            for: "__myim_extension_status__",
            timestamp: Date(),
            settings: Self.candidateSettings
        )
    }

    func candidates(for input: String) async -> [JavaScriptExtensionCandidate] {
        await candidates(
            for: input,
            timestamp: Date(),
            settings: Self.candidateSettings
        )
    }

    func calendarCandidates(for date: Date) async -> [CalendarFormatCandidate] {
        await candidates(
            for: "calendar",
            timestamp: date,
            settings: Self.formatSettings
        ).map {
            CalendarFormatCandidate(
                value: $0.value,
                preferenceID: $0.preferenceID
            )
        }
    }

    /// The formats `datetime.js` offers for days chosen on the calendar,
    /// given as `start` and `end` in `YYYY-MM-DD`
    func calendarRangeCandidates(
        for range: CalendarDateRangeSelection
    ) async -> [CalendarFormatCandidate] {
        await candidates(
            for: "calendar",
            timestamp: Date(),
            settings: Self.formatSettings,
            parameters: range.parameters(calendar: .current),
            functionName: "calendarRangeFormats"
        ).map {
            CalendarFormatCandidate(
                value: $0.value,
                preferenceID: $0.preferenceID
            )
        }
    }

    /// Keeps text that cannot be a date or time from waiting for the
    /// scripts, which alone decide whether it is one: every value is written
    /// with digits, except the first year of an era. The length is that of
    /// the longest candidate taken from the scripts
    nonisolated static func canBeDateTime(_ text: String) -> Bool {
        text.utf16.count <= 256
            && !text.contains(where: \.isNewline)
            && (text.contains { $0.isASCII && $0.isNumber }
                || text.contains("元年"))
    }

    /// The date, time, year of an era or range the scripts read in selected
    /// text, nil for any other text and where it can be more than one of
    /// them. Only the bundled scripts are given the text, never the user's
    func dateTimeReconversion(of text: String) async -> DateTimeReconversion? {
        var reconversions: [DateTimeReconversion] = []
        if Self.isEnabled(fileName: Self.dateReader.fileName) {
            guard let candidates = await read(text, with: Self.dateReader)
            else { return nil }
            if let date = Self.reconversion(of: text, from: candidates) {
                // Four digits are a date whenever they can be, such as 0901
                if text.utf8.count == 4,
                   text.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
                    return date
                }
                reconversions.append(date)
            }
        }
        for reader in Self.otherDateTimeReaders
        where Self.isEnabled(fileName: reader.fileName) {
            // Without an answer it is not known to be the only value
            guard let candidates = await read(text, with: reader)
            else { return nil }
            if let other = Self.reconversion(of: text, from: candidates) {
                reconversions.append(other)
            }
        }
        return reconversions.count == 1 ? reconversions[0] : nil
    }

    private func read(
        _ text: String,
        with reader: DateTimeReader
    ) async -> [JavaScriptExtensionCandidate]? {
        guard let directory = Self.builtInExtensionDirectory else { return nil }
        return await respond(
            to: reader.input ?? text,
            timestamp: Date(),
            settings: Self.formatSettings,
            parameters: reader.input == nil ? nil : ["text": text],
            functionName: reader.functionName,
            standardDirectory: directory
        )?.candidates
    }

    /// The first candidate says what was read, and the rest are its formats
    private static func reconversion(
        of text: String,
        from candidates: [JavaScriptExtensionCandidate]
    ) -> DateTimeReconversion? {
        guard let read = candidates.first,
              read.id == "input" || read.id == "range" else { return nil }
        var seen: Set<String> = [text]
        var formats: [DateTimeReconversion.Format] = []
        for candidate in candidates.dropFirst()
        where seen.insert(candidate.value).inserted {
            formats.append(.init(
                value: candidate.value,
                preferenceID: candidate.preferenceID
            ))
        }
        return DateTimeReconversion(
            input: read.id == "input" ? read.value : nil,
            formats: formats
        )
    }

    func timeCandidates(hour: Int, minute: Int) async -> [TimeFormatCandidate] {
        await candidates(
            for: "time",
            timestamp: Date(),
            settings: Self.formatSettings,
            parameters: [
                "hour": String(hour),
                "minute": String(minute)
            ]
        ).map {
            TimeFormatCandidate(
                value: $0.value,
                preferenceID: $0.preferenceID
            )
        }
    }

    /// The formats `time.js` offers for a range chosen on the time rail
    func timeRangeFormats(
        _ range: TimeRangeSelection
    ) async -> [TimeFormatCandidate] {
        await candidates(
            for: "time",
            timestamp: Date(),
            settings: Self.formatSettings,
            parameters: [
                "start": String(range.start),
                "end": String(range.end)
            ],
            functionName: "timeRangeFormats"
        ).map {
            TimeFormatCandidate(
                value: $0.value,
                preferenceID: $0.preferenceID
            )
        }
    }

    func nextInputCandidates(after value: String) async -> [String] {
        await candidates(
            for: value,
            timestamp: Date(),
            settings: [:],
            functionName: "nextInputCandidates"
        ).map(\.value)
    }

    /// The usable ones among `formats`, or the script's own without any, each
    /// with an example made from fixed or current days and times. Only the
    /// bundled scripts are asked; nil when they gave no answer
    func formatPreviews(
        of kind: StandardFeatureSettings.FormatKind,
        formats: [String]? = nil
    ) async -> [FormatPreview]? {
        await formatCandidates(
            of: kind,
            settings: formats.map { [kind.rawValue: $0] } ?? [:],
            functionName: "formatPreviews"
        )?.compactMap { candidate in
            candidate.label.map {
                FormatPreview(format: $0, example: candidate.value)
            }
        }
    }

    /// Takes the formats of whole ranges left from before out of the
    /// settings when the scripts give the same candidates without them.
    /// Without an answer they stay until this is done again
    func removeReproducedFormerFormats() async {
        for kind in StandardFeatureSettings.FormatKind.allCases
        where kind.isFormer {
            let settings = Self.formatSettings
            guard settings[kind.rawValue] != nil,
                  let reproduced = await formatCandidates(
                    of: kind,
                    settings: settings,
                    functionName: "reproducedFormats"
                  )?.compactMap(\.label),
                  !reproduced.isEmpty else { continue }
            // On the main thread, where the settings are edited
            await MainActor.run {
                // Edited meanwhile, the formats may not be given any more
                guard Self.formatSettings == settings else { return }
                StandardFeatureSettings().setFormats(
                    settings[kind.rawValue]?.filter {
                        !reproduced.contains($0)
                    },
                    for: kind
                )
            }
        }
    }

    private func formatCandidates(
        of kind: StandardFeatureSettings.FormatKind,
        settings: [String: [String]],
        functionName: String
    ) async -> [JavaScriptExtensionCandidate]? {
        guard let directory = Self.builtInExtensionDirectory else { return nil }
        let input = switch kind {
        case .date, .time, .formerDateRange: "calendar"
        case .separator, .formerTimeRange: "time"
        case .era: "gengou"
        }
        return await respond(
            to: input,
            timestamp: Date(),
            settings: settings,
            parameters: ["kind": kind.rawValue],
            functionName: functionName,
            standardDirectory: directory
        )?.candidates
    }

    private func candidates(
        for input: String,
        timestamp: Date,
        settings: [String: [String]],
        parameters: [String: String]? = nil,
        functionName: String? = nil
    ) async -> [JavaScriptExtensionCandidate] {
        await respond(
            to: input,
            timestamp: timestamp,
            settings: settings,
            parameters: parameters,
            functionName: functionName
        )?.candidates ?? []
    }

    /// With `standardDirectory`, only the scripts in it are run, also those
    /// left out of use, and the statuses of the extensions stay
    private func respond(
        to input: String,
        timestamp: Date,
        settings: [String: [String]],
        parameters: [String: String]?,
        functionName: String?,
        standardDirectory: URL? = nil
    ) async -> JavaScriptExtensionResponse? {
        guard !input.isEmpty,
              restartPolicy.allowsRequest(
                now: ProcessInfo.processInfo.systemUptime
              ) else { return nil }
        let wasRunning = process?.isRunning == true
        guard startIfNeeded() else { return nil }
        let timeoutMilliseconds = wasRunning
            ? Self.executionTimeoutMilliseconds
            : Self.coldStartTimeoutMilliseconds
        let request = JavaScriptExtensionRequest(
            input: input,
            timestamp: ISO8601DateFormatter().string(from: timestamp),
            timeZone: TimeZone.current.identifier,
            extensionDirectories: standardDirectory.map { [$0.path] }
                ?? Self.extensionDirectories,
            disabledFileNames: standardDirectory == nil
                ? Self.disabledFileNames.sorted()
                : [],
            settings: settings,
            parameters: parameters,
            functionName: functionName
        )
        guard let data = try? JSONEncoder().encode(request) else { return nil }

        let response = await withCheckedContinuation { continuation in
            let timeout = Task { [weak self] in
                try? await Task.sleep(
                    for: .milliseconds(timeoutMilliseconds)
                )
                guard !Task.isCancelled else { return }
                await self?.timeout(request.id)
            }
            pending[request.id] = PendingRequest(
                continuation: continuation,
                timeout: timeout
            )
            do {
                try inputPipe?.fileHandleForWriting.write(contentsOf: data)
                try inputPipe?.fileHandleForWriting.write(contentsOf: Data([0x0A]))
            } catch {
                finish(request.id, response: nil)
                stopHost()
            }
        }
        if let response {
            restartPolicy.recordResponse()
            if standardDirectory == nil {
                latestStatuses = Dictionary(
                    uniqueKeysWithValues: response.statuses.map { ($0.fileName, $0) }
                )
            }
            latestRuntimeError = nil
        }
        return response
    }

    private func startIfNeeded() -> Bool {
        if process?.isRunning == true { return true }
        guard let executableURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers")
            .appendingPathComponent("myim-extension-host") as URL? else {
            return false
        }
        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = executableURL
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { await self?.hostTerminated() }
        }
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { await self?.receive(data) }
        }
        do {
            try process.run()
            self.process = process
            self.inputPipe = inputPipe
            self.outputPipe = outputPipe
            return true
        } catch {
            return false
        }
    }

    private func receive(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            outputBuffer.removeSubrange(...newline)
            guard let response = try? JSONDecoder().decode(
                JavaScriptExtensionResponse.self,
                from: Data(line)
            ) else { continue }
            if !response.errors.isEmpty {
                NSLog("拡張機能: %@", response.errors.joined(separator: " / "))
            }
            finish(response.id, response: response)
        }
    }

    private func timeout(_ id: UUID) {
        guard pending[id] != nil else { return }
        latestRuntimeError = "実行の制限時間を超過"
        let paused = restartPolicy.recordTimeout(
            now: ProcessInfo.processInfo.systemUptime
        )
        Self.logger.notice(
            "extension host timed out paused=\(paused, privacy: .public)"
        )
        finish(id, response: nil)
        stopHost()
    }

    private func finish(_ id: UUID, response: JavaScriptExtensionResponse?) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.continuation.resume(returning: response)
    }

    private func hostTerminated() {
        let requests = pending
        pending.removeAll()
        for request in requests.values {
            request.timeout.cancel()
            request.continuation.resume(returning: nil)
        }
        process = nil
        inputPipe = nil
        outputPipe = nil
        outputBuffer.removeAll(keepingCapacity: true)
    }

    private func stopHost() {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        process?.terminate()
        process = nil
        inputPipe = nil
        outputPipe = nil
        outputBuffer.removeAll(keepingCapacity: true)
    }

    /// The standard scripts, then the user's folder, whose edited standard
    /// scripts run in place of the bundled ones
    private static var extensionDirectories: [String] {
        [builtInExtensionDirectory, userExtensionDirectory]
            .compactMap { $0?.path }
    }

    private nonisolated static var disabledFileNames: Set<String> {
        Set(UserDefaults.standard.stringArray(
            forKey: disabledFileNamesDefaultsKey
        ) ?? [])
    }

    private nonisolated static func extensionUpdateStates(
        in destination: URL
    ) -> [String: DefaultExtensionUpdateState] {
        guard let report = migrateStandardExtensions(in: destination) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: report.statuses.map {
            ($0.fileName, $0.state)
        })
    }

    private nonisolated static func prefixMetadata(in source: String) -> String? {
        let prefixes = JavaScriptExtensionMetadata.values(
            "myim-prefix",
            in: source
        )
        return prefixes.isEmpty ? nil : prefixes.joined(separator: ", ")
    }
}
