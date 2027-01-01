import AppKit
import InputMethodKit

private let bundleIdentifier = "io.github.sendarionn.inputmethod.myime"
private let connectionName = "\(bundleIdentifier).connection"

if let command = CommandLine.arguments.dropFirst().first {
    do {
        switch command {
        case "--build-info":
            try BuildIdentityReporter.printCurrent()
        case "--input-source-status":
            print("registered=\(InputSourceRegistrationManager.isRegistered ? 1 : 0)")
            print("enabled=\(InputSourceRegistrationManager.isEnabled ? 1 : 0)")
            print("selected=\(InputSourceRegistrationManager.isSelected ? 1 : 0)")
            print("fallback-selected=\(InputSourceRegistrationManager.isFallbackSelected ? 1 : 0)")
            print("legacy-registered=\(InputSourceRegistrationManager.isLegacyRegistered ? 1 : 0)")
            print("legacy-enabled=\(InputSourceRegistrationManager.isLegacyEnabled ? 1 : 0)")
            print("legacy-selected=\(InputSourceRegistrationManager.isLegacySelected ? 1 : 0)")
        case "--register-input-source":
            try InputSourceRegistrationManager.register(
                bundleURL: Bundle.main.bundleURL
            )
        case "--enable-input-source":
            try InputSourceRegistrationManager.enableMyIM()
        case "--disable-legacy-input-source":
            try InputSourceRegistrationManager.disableLegacyMyIM()
        case "--select-input-source":
            try InputSourceRegistrationManager.selectMyIM()
        case "--select-fallback-input-source":
            try InputSourceRegistrationManager.selectFallback()
        case "--install-default-extensions":
            guard JavaScriptExtensionClient.prepareUserExtensionDirectory()
                != nil else {
                throw NSError(
                    domain: "myim.command",
                    code: 3,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "拡張フォルダを用意できません"
                    ]
                )
            }
            // Asked in the dialog when myim next starts on the screen
            let conflicts = JavaScriptExtensionClient.defaultExtensionConflicts()
            if !conflicts.isEmpty {
                print("DEFAULT_EXTENSION_UPDATES_PENDING=\(conflicts.joined(separator: ","))")
            }
        case "--verify-panel-runtime":
            try InputPanelRuntimeVerifier.verify()
        default:
            throw NSError(
                domain: "myim.command",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "不明なコマンド: \(command)"]
            )
        }
        exit(EXIT_SUCCESS)
    } catch {
        fputs("myim: \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
BuildIdentityReporter.writeRuntimeStatus()
guard let server = IMKServer(
    name: connectionName,
    bundleIdentifier: bundleIdentifier
) else {
    NSLog("myim: IMKServer initialization failed bundle=%@ connection=%@", bundleIdentifier, connectionName)
    exit(EXIT_FAILURE)
}

NSLog("myim: IMKServer initialized bundle=%@ connection=%@", bundleIdentifier, connectionName)

let passwordInputSourceRecovery = PasswordInputSourceRecoveryController.shared
passwordInputSourceRecovery.start()
MainThreadStallMonitor.shared.start()
BrowserActivePageMonitor.shared.start()
MyIMFeatureShortcut.removeRetiredSettings()
// With a host of its own, so that the candidates do not wait for it
Task { await JavaScriptExtensionClient().removeReproducedFormerFormats() }
SelectionServiceShortcutStore.setDefaultOnce()
MainActor.assumeIsolated { DefaultExtensionUpdatePrompter.shared.start() }

withExtendedLifetime((server, passwordInputSourceRecovery)) {
    application.run()
}
