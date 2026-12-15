import AppKit
import CoreGraphics
import MyIMECore
import os

/// After myim is updated, opens the update dialog once for bundled
/// JavaScript extensions edited locally that have a newer bundled version,
/// without the user opening the settings. Without the user's screen, as
/// over SSH or with another user in front, it waits for the session to
/// come to the screen. Nothing is shown while text is being composed
@MainActor
final class DefaultExtensionUpdatePrompter {
    static let shared = DefaultExtensionUpdatePrompter()

    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "default-extensions"
    )
    /// Lets the input session that launched myim settle first
    private static let launchDelay: TimeInterval = 1.5
    private static let composingRetryDelay: TimeInterval = 2

    private var hasPresented = false
    private var isChecking = false
    private var sessionObserver: NSObjectProtocol?

    private init() {}

    func start() {
        schedule(after: Self.launchDelay)
    }

    private func schedule(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.check()
        }
    }

    private func check() {
        guard !hasPresented, !isChecking else { return }
        isChecking = true
        Task.detached(priority: .utility) {
            let conflicts = JavaScriptExtensionClient.defaultExtensionConflicts()
            await MainActor.run { [weak self] in
                self?.isChecking = false
                self?.decide(conflicts: conflicts)
            }
        }
    }

    private func decide(conflicts: [String]) {
        let action = DefaultExtensionUpdatePrompt.action(
            conflicts: conflicts,
            hasPresented: hasPresented,
            isPresenting: InputController.isPresentingExtensionUpdates,
            isSessionOnConsole: Self.isSessionOnConsole,
            isComposing: InputController.isComposingText
        )
        switch action {
        case .none:
            break
        case .waitForSession:
            Self.logger.notice("default extension update waits for the session count=\(conflicts.count, privacy: .public)")
            waitForSession()
        case .retryLater:
            schedule(after: Self.composingRetryDelay)
        case .present(let fileNames):
            hasPresented = true
            Self.logger.notice("default extension update offered files=\(fileNames.joined(separator: ","), privacy: .public)")
            InputController.offerDefaultExtensionUpdates()
        }
    }

    private func waitForSession() {
        guard sessionObserver == nil else { return }
        sessionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let observer = self.sessionObserver {
                    NSWorkspace.shared.notificationCenter.removeObserver(observer)
                    self.sessionObserver = nil
                }
                self.schedule(after: Self.launchDelay)
            }
        }
    }

    /// The user's own session is on the screen and has one to show on
    private static var isSessionOnConsole: Bool {
        guard !NSScreen.screens.isEmpty,
              let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        return (session[kCGSessionOnConsoleKey as String] as? Bool) == true
    }
}
