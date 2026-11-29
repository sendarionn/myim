import AppKit
import SwiftUI

#if canImport(Translation)
import Translation

private final class TranslationHostPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Language pairs macOS was found not to translate, as not supported or
/// not downloaded, kept for the process so their panels are not made room
/// for; a launch asks again, as after the languages are downloaded
enum TranslationPairAvailability {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var unavailable: Set<String> = []

    static func isUnavailable(from source: String, to target: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return unavailable.contains(key(source, target))
    }

    static func record(from source: String, to target: String, available: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if available {
            unavailable.remove(key(source, target))
        } else {
            unavailable.insert(key(source, target))
        }
    }

    private static func key(_ source: String, _ target: String) -> String {
        "\(source)>\(target)"
    }

    nonisolated(unsafe) private static var hasChecked = false

    /// Asks once per launch which of the pairs macOS translates, so the
    /// first candidate chosen is not made room for in vain
    static func checkOnce(pairs: [(source: String, target: String)]) {
        lock.lock()
        let checks = !hasChecked
        hasChecked = true
        lock.unlock()
        guard checks, #available(macOS 15.0, *) else { return }
        Task.detached {
            let availability = LanguageAvailability()
            for pair in pairs {
                let status = await availability.status(
                    from: Locale.Language(identifier: pair.source),
                    to: Locale.Language(identifier: pair.target)
                )
                record(from: pair.source, to: pair.target, available: status == .installed)
            }
        }
    }
}

@available(macOS 15.0, *)
@MainActor
final class AppleTranslationCandidateProvider {
    private let panel: TranslationHostPanel
    private let host: NSHostingController<AnyView>
    private var pendingCompletion: ((String?) -> Void)?

    init() {
        host = NSHostingController(rootView: AnyView(EmptyView()))
        panel = TranslationHostPanel(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 360, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.contentViewController = host
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
    }

    /// `text` from the language `sourceIdentifier` into `targetIdentifier`;
    /// nil for a pair macOS does not translate
    func translate(
        _ text: String,
        sourceIdentifier: String,
        targetIdentifier: String
    ) async -> String? {
        let sourceLanguage = Locale.Language(identifier: sourceIdentifier)
        let targetLanguage = Locale.Language(identifier: targetIdentifier)
        let availability = LanguageAvailability()
        let status = await availability.status(
            from: sourceLanguage,
            to: targetLanguage
        )
        // Not translated here until languages are downloaded
        TranslationPairAvailability.record(
            from: sourceIdentifier,
            to: targetIdentifier,
            available: status == .installed
        )
        guard status != .unsupported else { return nil }
        guard status != .supported else { return nil }

        if status == .installed {
            if #available(macOS 26.0, *) {
                let session = TranslationSession(
                    installedSource: sourceLanguage,
                    target: targetLanguage
                )
                do {
                    let response = try await session.translate(text)
                    return response.targetText
                } catch {
                    return nil
                }
            }
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                finishPendingTranslation(with: nil)
                pendingCompletion = { result in
                    continuation.resume(returning: result)
                }
                host.rootView = AnyView(
                    AppleTranslationRequestView(
                        text: text,
                        sourceLanguage: sourceLanguage,
                        targetLanguage: targetLanguage
                    ) { [weak self] result in
                        self?.finishPendingTranslation(with: result)
                    }
                )
                panel.alphaValue = 0
                panel.ignoresMouseEvents = true
                panel.orderFrontRegardless()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishPendingTranslation(with: nil)
            }
        }
    }

    private func finishPendingTranslation(with result: String?) {
        panel.orderOut(nil)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?(result)
    }
}

@available(macOS 15.0, *)
private struct AppleTranslationRequestView: View {
    let text: String
    let sourceLanguage: Locale.Language
    let targetLanguage: Locale.Language
    let completion: (String?) -> Void
    @State private var completed = false

    var body: some View {
        EmptyView()
            .translationTask(
                source: sourceLanguage,
                target: targetLanguage
            ) { session in
                guard !completed else { return }
                do {
                    try await session.prepareTranslation()
                    let translated = try await session.translate(text)
                    completed = true
                    completion(translated.targetText)
                } catch {
                    completed = true
                    completion(nil)
                }
            }
    }
}
#endif
