import Foundation
import MyIMECore
import os

actor JavaScriptExtensionClient {
    struct ExtensionInfo: Sendable {
        let fileName: String
        let prefix: String?
        let isEnabled: Bool
        let status: JavaScriptExtensionStatus?
        let updateState: DefaultExtensionUpdateState
    }

    private static let disabledFileNamesDefaultsKey =
        "DisabledJavaScriptExtensionFileNames"
    private static let logger = Logger(
        subsystem: "com.sendarionn.myim",
        category: "javascript-extension"
    )
    /// The date and time candidates have no switch any more; extensions
    /// written for it, the user's own included, still read this value
    private static let candidateSettings = [
        "dateTimeCandidatesEnabled": ["true"]
    ]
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

    private nonisolated static var builtInExtensionDirectory: URL? {
        Bundle.main.resourceURL?
            .appendingPathComponent("Extensions", isDirectory: true)
    }

    @discardableResult
    nonisolated static func prepareUserExtensionDirectory() -> URL? {
        guard let user = userExtensionDirectory else { return nil }
        guard let builtIn = builtInExtensionDirectory else {
            try? FileManager.default.createDirectory(
                at: user,
                withIntermediateDirectories: true
            )
            return user
        }
        do {
            try DefaultExtensionInstaller.installIfNeeded(
                from: builtIn,
                into: user
            )
        } catch {
            NSLog("標準JavaScript拡張の初期配置に失敗: %@", error.localizedDescription)
            try? FileManager.default.createDirectory(
                at: user,
                withIntermediateDirectories: true
            )
        }
        return user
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
    }

    nonisolated static func isEnabled(fileName: String) -> Bool {
        !disabledFileNames.contains(fileName)
    }

    /// The switch of the external information panel is gone. Turned off, it
    /// leaves the user's own page out of use until it is added again in the
    /// list of extensions; done once, as the saved value is then removed
    nonisolated static func migrateExternalInformationPanelSetting() {
        let key = "ExternalInformationPanelEnabled"
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) != nil else { return }
        let fileName = JavaScriptExtensionConfiguration
            .externalInformationFileName
        // The unedited default is removed here, before looking for the file
        if !defaults.bool(forKey: key),
           let directory = prepareUserExtensionDirectory(),
           FileManager.default.fileExists(
               atPath: directory.appendingPathComponent(fileName).path
           ) {
            setEnabled(false, fileName: fileName)
        }
        defaults.removeObject(forKey: key)
    }

    func extensionInfos() -> (items: [ExtensionInfo], runtimeError: String?) {
        guard let directory = Self.userExtensionDirectory else {
            return ([], "拡張フォルダが見つかりません")
        }
        let updateStates = Self.extensionUpdateStates(in: directory)
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? [])
            .filter { $0.pathExtension.lowercased() == "js" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let disabled = Self.disabledFileNames
        let items = files.map { file -> ExtensionInfo in
            let source = try? String(contentsOf: file, encoding: .utf8)
            return ExtensionInfo(
                fileName: file.lastPathComponent,
                prefix: source.flatMap(Self.prefixMetadata),
                isEnabled: !disabled.contains(file.lastPathComponent),
                status: latestStatuses[file.lastPathComponent],
                updateState: updateStates[file.lastPathComponent]
                    ?? .userExtension
            )
        }
        return (items, latestRuntimeError)
    }

    func resolveExtensionUpdates(
        fileNames: Set<String>,
        resolution: DefaultExtensionConflictResolution
    ) -> String? {
        guard let source = Self.builtInExtensionDirectory,
              let destination = Self.userExtensionDirectory else {
            return "拡張フォルダが見つかりません"
        }
        var failures: [String] = []
        for fileName in fileNames.sorted() {
            do {
                try DefaultExtensionInstaller.resolveConflicts(
                    fileNames: [fileName],
                    resolution: resolution,
                    from: source,
                    into: destination
                )
            } catch {
                failures.append("\(fileName): \(error.localizedDescription)")
            }
        }
        reload()
        guard !failures.isEmpty else { return nil }
        return "JavaScript拡張を更新できませんでした\n"
            + failures.joined(separator: "\n")
    }

    /// The bundled extensions edited locally that have a newer bundled
    /// version, after the usual automatic updates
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
                into: destination
            ).failures
        } catch {
            failures = [error.localizedDescription]
        }
        reload()
        guard !failures.isEmpty else { return nil }
        return "JavaScript拡張を更新できませんでした\n"
            + failures.joined(separator: "\n")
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
        await candidates(for: "calendar", timestamp: date, settings: [:])
            .map {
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
            settings: [:],
            parameters: range.parameters(calendar: .current),
            functionName: "calendarRangeFormats"
        ).map {
            CalendarFormatCandidate(
                value: $0.value,
                preferenceID: $0.preferenceID
            )
        }
    }

    func timeCandidates(hour: Int, minute: Int) async -> [TimeFormatCandidate] {
        await candidates(
            for: "time",
            timestamp: Date(),
            settings: [:],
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
            settings: [:],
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

    private func candidates(
        for input: String,
        timestamp: Date,
        settings: [String: [String]],
        parameters: [String: String]? = nil,
        functionName: String? = nil
    ) async -> [JavaScriptExtensionCandidate] {
        guard !input.isEmpty,
              restartPolicy.allowsRequest(
                now: ProcessInfo.processInfo.systemUptime
              ) else { return [] }
        let wasRunning = process?.isRunning == true
        guard startIfNeeded() else { return [] }
        let timeoutMilliseconds = wasRunning
            ? Self.executionTimeoutMilliseconds
            : Self.coldStartTimeoutMilliseconds
        let request = JavaScriptExtensionRequest(
            input: input,
            timestamp: ISO8601DateFormatter().string(from: timestamp),
            timeZone: TimeZone.current.identifier,
            extensionDirectories: Self.extensionDirectories,
            disabledFileNames: Self.disabledFileNames.sorted(),
            settings: settings,
            parameters: parameters,
            functionName: functionName
        )
        guard let data = try? JSONEncoder().encode(request) else { return [] }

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
            latestStatuses = Dictionary(
                uniqueKeysWithValues: response.statuses.map { ($0.fileName, $0) }
            )
            latestRuntimeError = nil
            return response.candidates
        }
        return []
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
                NSLog("JavaScript拡張: %@", response.errors.joined(separator: " / "))
            }
            finish(response.id, response: response)
        }
    }

    private func timeout(_ id: UUID) {
        guard pending[id] != nil else { return }
        latestRuntimeError = "JavaScript拡張の実行が制限時間を超えました"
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

    private static var extensionDirectories: [String] {
        if let user = userExtensionDirectory,
           FileManager.default.fileExists(atPath: user.path) {
            return [user.path]
        }
        if let user = prepareUserExtensionDirectory() {
            return [user.path]
        }
        return Bundle.main.resourceURL.map {
            [$0.appendingPathComponent("Extensions", isDirectory: true).path]
        } ?? []
    }

    private nonisolated static var disabledFileNames: Set<String> {
        Set(UserDefaults.standard.stringArray(
            forKey: disabledFileNamesDefaultsKey
        ) ?? [])
    }

    private nonisolated static func extensionUpdateStates(
        in destination: URL
    ) -> [String: DefaultExtensionUpdateState] {
        guard let source = builtInExtensionDirectory,
              let report = try? DefaultExtensionInstaller.installIfNeeded(
                from: source,
                into: destination
              ) else { return [:] }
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
