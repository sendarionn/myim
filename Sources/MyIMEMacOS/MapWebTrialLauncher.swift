import Darwin
import Foundation
import MyIMECore
import Security

/// The process of one Google Maps panel, from its start to its end.
///
/// It is started from myim's own bundle, and the pipes made for it are the
/// only way in: no other process can open them, and nothing is written to a
/// file. It is told to open its panel only once its running code is found to
/// be myim's own. Everything that may take time is done off the main thread;
/// the callbacks come on it
final class GoogleMapsPanelProcess: @unchecked Sendable {
    /// How long the process may take to end by itself once told to
    private static let endingTime: TimeInterval = 2

    private let queue = DispatchQueue(label: "myim.googleMapsPanel")
    private let onResult: (GoogleMapsPanel.Result) -> Void
    /// Told whether it ended other than by closing its panel
    private let onEnd: (Bool) -> Void
    // Touched only on the queue
    private var process: Process?
    private var input: FileHandle?
    private var reader = GoogleMapsPanel.LineReader()
    private var isClosed = false
    private var hasEnded = false

    init(
        onResult: @escaping (GoogleMapsPanel.Result) -> Void,
        onEnd: @escaping (Bool) -> Void
    ) {
        self.onResult = onResult
        self.onEnd = onEnd
    }

    func start(_ opening: GoogleMapsPanel.Opening) {
        queue.async { self.run(opening) }
    }

    /// The panel closes when its input ends, also when myim itself has gone
    func close() {
        queue.async {
            guard !self.isClosed else { return }
            self.isClosed = true
            try? self.input?.close()
            self.input = nil
            guard let process = self.process else { return }
            self.queue.asyncAfter(deadline: .now() + Self.endingTime) {
                if process.isRunning { process.terminate() }
            }
        }
    }

    private func run(_ opening: GoogleMapsPanel.Opening) {
        guard !isClosed else { return }
        let bundleURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers")
            .appendingPathComponent("myim-google-maps.app")
        guard let line = GoogleMapsPanel.line(opening),
              let requirement = GoogleMapsPanelSignature.requirement(of: bundleURL) else {
            NSLog("地図パネルの署名を確認できません")
            end(failed: true)
            return
        }
        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = bundleURL
            .appendingPathComponent("Contents/MacOS/myim-external-browser")
        // Only what the process needs; the rest describes myim itself
        process.environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "SHELL", "LANG",
             "__CF_USER_TEXT_ENCODING"].contains($0.key)
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            outputPipe.fileHandleForReading.readabilityHandler = nil
            let failed = process.terminationReason != .exit
                || process.terminationStatus != 0
            self?.queue.async { self?.end(failed: failed) }
        }
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.queue.async { self?.receive(data) }
        }
        do {
            try process.run()
        } catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            NSLog("地図パネルの起動に失敗: %@", error.localizedDescription)
            end(failed: true)
            return
        }
        self.process = process
        let input = inputPipe.fileHandleForWriting
        // Writing to a process that has ended must not end myim
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard GoogleMapsPanelSignature.process(
            process.processIdentifier,
            satisfies: requirement
        ), (try? input.write(contentsOf: line)) != nil else {
            NSLog("地図パネルのプロセスを確認できません")
            try? input.close()
            process.terminate()
            return
        }
        self.input = input
    }

    private func receive(_ data: Data) {
        guard let line = reader.append(data),
              let result = try? JSONDecoder().decode(
                GoogleMapsPanel.Result.self,
                from: line
              ) else { return }
        DispatchQueue.main.async { self.onResult(result) }
    }

    private func end(failed: Bool) {
        guard !hasEnded else { return }
        hasEnded = true
        isClosed = true
        try? input?.close()
        input = nil
        process = nil
        DispatchQueue.main.async { self.onEnd(failed) }
    }
}

/// Whether the panel is myim's own code. A build signed ad hoc has no signer
/// to compare, so there the code itself, by its hash, has to be the one in
/// the bundle
private enum GoogleMapsPanelSignature {
    /// What the running process has to satisfy: the designated requirement
    /// of the bundle, once that is intact and signed as myim itself is
    static func requirement(of bundleURL: URL) -> SecRequirement? {
        var helper: SecStaticCode?
        var identifier: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &helper) == errSecSuccess,
              let helper,
              SecRequirementCreateWithString(
                "identifier \"\(GoogleMapsPanel.bundleIdentifier)\"" as CFString,
                [],
                &identifier
              ) == errSecSuccess,
              SecStaticCodeCheckValidity(
                helper,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                identifier
              ) == errSecSuccess else { return nil }
        var own: SecCode?
        var ownStatic: SecStaticCode?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
              SecCodeCopyStaticCode(own, [], &ownStatic) == errSecSuccess,
              let ownStatic,
              let ownSigner = signer(of: ownStatic),
              let helperSigner = signer(of: helper),
              ownSigner == helperSigner else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(helper, [], &requirement)
                == errSecSuccess else { return nil }
        return requirement
    }

    /// The process is a child not yet waited for, so its number cannot have
    /// passed to another one
    static func process(_ process: pid_t, satisfies requirement: SecRequirement) -> Bool {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: process] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// The signer's certificate, empty when signed ad hoc; nil when it cannot
    /// be told
    private static func signer(of code: SecStaticCode) -> Data? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(
            code,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information
        ) == errSecSuccess,
              let information = information as? [String: Any] else { return nil }
        guard let certificates = information[kSecCodeInfoCertificates as String]
                as? [SecCertificate],
              let leaf = certificates.first else { return Data() }
        return SecCertificateCopyData(leaf) as Data
    }
}
